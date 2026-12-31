implement Lucifer;

#
# lucifer - Lucifer WM Tiler
#
# Fullscreen three-zone layout for InferNode:
#   Left  (~30%): Conversation  — luciconv goroutine
#   Centre(~45%): Presentation  — lucipres wmclient app (via wmsrv)
#   Right (~25%): Context       — lucictx goroutine
#
# lucifer owns:
#   - the main Window (via wmclient)
#   - header bar drawing (logo, label, status, accent bar)
#   - zone separators
#   - Screen + sub-Image allocation for conv and ctx zones
#   - a mini wmsrv (preswmloop) for the presentation zone
#   - mouse routing by X position to zone channels
#   - keyboard routing (all to conv)
#   - nslistener for "status"/"label" header events
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Font, Point, Rect, Image, Display, Screen, Pointer, Wmcontext: import draw;

include "arg.m";

include "bufio.m";

include "imagefile.m";

include "wmclient.m";
	wmclient: Wmclient;

include "wmsrv.m";
	wmsrv: Wmsrv;
	Client: import wmsrv;

include "lucitheme.m";

include "menu.m";

include "softkbd.m";

include "keyboard.m";
	softkbd: Softkbd;

include "tk.m";
include "icon.m";
	icon: Icon;
include "mickey.m";

Lucifer: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

# --- Inline module declarations for zone apps ---

LuciConv: module {
	PATH: con "/dis/luciconv.dis";
	init: fn(img: ref Draw->Image, dsp: ref Draw->Display,
	         font: ref Draw->Font, mfont: ref Draw->Font,
	         mountpt: string, actid: int,
	         mouse: chan of ref Draw->Pointer,
	         kbd:   chan of int,
	         evch:  chan of string,
	         rsz:   chan of ref Draw->Image);
};

LuciCtx: module {
	PATH: con "/dis/lucictx.dis";
	init: fn(img: ref Draw->Image, dsp: ref Draw->Display,
	         font: ref Draw->Font,
	         mountpt: string, actid: int,
	         mouse: chan of ref Draw->Pointer,
	         evch:  chan of string,
	         rsz:   chan of ref Draw->Image,
	         req:   chan of string);
};

LuciPres: module {
	PATH: con "/dis/lucipres.dis";
	init: fn(ctxt: ref Draw->Context, args: list of string);
	deliverevent: fn(ev: string);
	# Hand lucipres the current shared presscr so it can allocate
	# top-most overlay windows (context menus) above the app windows.
	# Re-sent on every resize because handleresize() rebuilds presscr.
	setpresscr: fn(scr: ref Draw->Screen);
};

# presrender is the content renderer factored out of lucipres: a peer
# wmclient window that draws the currently-centered CONTENT artifact
# (markdown/mermaid/image/pdf/code/table/diff).  lucifer spawns one per
# activity and z-orders its window like an app — shown when the current
# artifact is content, hidden when it's an app or the taskboard.
Presrender: module {
	PATH: con "/dis/wm/presrender.dis";
	init: fn(ctxt: ref Draw->Context, args: list of string);
	deliverevent: fn(ev: string);
};

GuiApp: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

# --- Module-level state ---

stderr: ref Sys->FD;
display: ref Display;
win: ref Wmclient->Window;
mainwin: ref Image;		# the main window image (full frame)
lucitheme_g: Lucitheme;		# kept for live theme reload

# App slot tracking
#
# Each GUI app launched into the presentation zone gets one AppSlot.
# The slot tracks the app's artifact ID and its wmsrv Client handle.
# The Client is populated by preswmloop when the app sends its first join.
#
# Z-order management (show/hide):
#   Each app window is allocated ONCE at first !reshape and lives forever
#   until killapp().  Visibility is managed via Client.top() / Client.bottom()
#   which move the window up or down the Screen's z-stack without reallocating.
#
#   Client.hide() and Client.unhide() are empty stubs in wmsrv.b — do NOT call them.
#
# Each app gets a per-app wmchan relay (appwmrelay goroutine) that intercepts
# the wmlib registration, records a token→id mapping, then forwards to the
# task's wmsrv.  preswmloop's join handler looks up c.token to find the
# artifact id, so the mapping is independent of join order.
AppSlot: adt {
	id:     string;
	owneract: int;		# activity that created this app (immutable after alloc)
	client: ref Client;	# its first connection: the main window, filling the zone
	pid:	int;		# app's main proc and process group, -1 until it runs
	others:	list of ref Other;	# its later connections, oldest first (relayout)
	kbd:	ref Client;	# which of them typing goes to; nil is client
	div:	ref Image;	# the line between its main window and the others

	top:	fn(a: self ref AppSlot);
	bottom:	fn(a: self ref AppSlot);
	focus:	fn(a: self ref AppSlot): ref Client;
	other:	fn(a: self ref AppSlot, c: ref Client): ref Other;
};

# One of an app's other windows: a dialog, wm/deb's Stack window.
Other: adt {
	c:	ref Client;
	h:	int;		# the height it asked for; 0 while it is unmapped
};
MINOTHERH: con 24;	# the least an app's other window is given
DIVIDERH: con 2;	# the line above an app's other windows
MAXAPPSLOTS: con 48;
MAXTOKENPENDING: con 16;

# Per-task presentation state.  Each task/activity gets its own wmsrv
# instance, preswmloop, and app slot array.  GUI apps launched for a
# task inherit that task's namespace — /chan/wmctl resolves to the
# task's wmsrv, making cross-task leaks structurally impossible.
#
# All tasks share a single presscr (Screen on pressubimg).  Each task's
# app windows live on that shared Screen; visibility is z-order managed
# per-task by each task's preswmloop.  switchactivity() tops the active
# task's windows and bottoms the rest.
TaskPres: adt {
	actid:		int;
	wmsrvmod:	Wmsrv;			# per-task wmsrv module instance (Dis isolation)
	wmchan:		chan of (string, chan of (string, ref Wmcontext));
	join:		chan of (ref Client, chan of string);
	req:		chan of (ref Client, array of byte, Sys->Rwrite);
	appslots:	array of ref AppSlot;
	nappslots:	int;
	activeappid:	string;
	applock:	chan of int;
	pendingtokens:	array of int;
	pendingids:	array of string;
	npendingtokens:	int;
	rszch:		chan of Rect;		# resize channel for this task's preswmloop
	preslooppid:	int;			# pid of this task's preswmloop
	done:		chan of int;		# teardowntask -> joinrelay, reqrelay
};

MAXTASKPRES: con 32;
taskpres: array of ref TaskPres;
ntaskpres := 0;
curtaskpres: ref TaskPres;		# currently active task's presentation state
lucipresclient: ref Client;		# lucipres wmclient (set by preswmloop on its join)
presrenderclient: ref Client;		# presrender wmclient (content renderer)
# The wmsrv tokens lucipres and presrender registered with, recorded by
# infrawmrelay before the registration reaches wmsrv, so preswmloop
# knows which join is which; -1 until then and once matched.
lucipretoken := -1;
presrendertoken := -1;
presrender_g: Presrender;		# loaded presrender module ref
showpresrender := 0;			# 1 when the current artifact is presrender content

# Legacy aliases — these point into curtaskpres for code that hasn't
# been migrated yet.  Will be removed once all functions use TaskPres.
wmchan: chan of (string, chan of (string, ref Wmcontext));
appslots: array of ref AppSlot;
nappslots := 0;
activeappid: string;
pendingtokens: array of int;
pendingids: array of string;
npendingtokens := 0;
applock: chan of int;

# Colors (header only)
bgcol: ref Image;
bordercol: ref Image;
headercol: ref Image;
accentcol: ref Image;
textcol: ref Image;
dimcol: ref Image;

# Fonts
mainfont: ref Font;
monofont: ref Font;

# Logo
logoimg: ref Image;
logobig: ref Image;	# mobile-only enlarged copy of logoimg (lazy, cached)

# Mount point and activity
mountpt: string;
actid := -1;
actlabel: string;
actstatus: string;

# Task tile state
TileInfo: adt {
	id:       int;
	label:    string;
	status:   string;
	urgency:  int;
	x:        int;		# left pixel (cached for hit testing)
	w:        int;		# width in pixels
};
tiles: array of ref TileInfo;
ntiles := 0;
tilescrollx := 0;		# horizontal scroll offset for tile strip
tiletotalw := 0;		# total pixel width of all tiles (for scroll cap)
blinkon := 0;			# toggled by tileblinker goroutine
tilelock: chan of int;		# mutex for tiles/ntiles/blinkon access
blinkwake: chan of int;		# a tile became urgent: the blinker starts again

# Urgency colors (allocated from theme)
yellowcol: ref Image;
redcol: ref Image;
greencol: ref Image;
redtextcol, yellowtextcol, accenttextcol: ref Image;	# text on those fills

# Menu module
menumod: Menu;
Popup: import menumod;

# Zone boundaries (set on every layout pass, used by mouseproc)
pres_zone_minx := 0;
pres_zone_maxx := 0;
ctx_zone_minx := 0;
preszone: Rect;			# current presentation zone rect
# Main preswmloop channels — all tasks' wmsrv events relay into these
mainjoin: chan of (ref Client, chan of string);
mainreq: chan of (ref Client, array of byte, Sys->Rwrite);

# Last known mouse X — updated by mouseproc, used by kbdproc for focus-follows-mouse
lastmousex := 0;

# Zone layout percentages (default; modified by ctx expand/restore)
conv_pct := 30;
pres_pct := 45;

# KLUDGE-MOBILE-ACCORDION-INFR-119 — temporary mobile layout.
#
# This block and every other site tagged KLUDGE-MOBILE-ACCORDION-INFR-119
# is a stopgap that bends Lucifer's monolithic three-sub-image
# compositor into a tap-to-expand accordion for phones. The proper
# architecture (INFR-119) splits LuciConv / LuciCtx / LuciPres into
# real wm windows and drives layout from a generic wm/pager daemon —
# at that point all KLUDGE-MOBILE-ACCORDION-INFR-119 marked code
# should be deleted wholesale, not edited. Do not extend this code
# expecting it to live long.
#
# When $infmobile is "1" in the environment Lucifer was started in
# (boot-mobile.sh sets it), zonerects() / drawchrome() / mouseproc
# switch to a stacked accordion layout. expanded_zone is the index of
# the zone whose body is visible (0 = conv, 1 = pres, 2 = ctx); the
# other two zones collapse to a tappable title bar. Title bar geometry
# is recorded on every layout pass so mouseproc can route taps.
#
# touch is $infmobile itself: finger-sized header, tiles and tab strips,
# and the keyboard on the screen.  mobile is the accordion layout, chosen
# by chooselayout() from the screen's shape: always on a phone; on a
# tablet ($inftablet, boot-mobile.sh --tablet: an iPad) only while it is
# held upright, the desktop's three columns while it is on its side.
touch := 0;
tablet := 0;
mobile := 0;
expanded_zone := 0;
mobile_conv_title_y := 0;
mobile_pres_title_y := 0;
mobile_ctx_title_y := 0;

# KLUDGE-MOBILE-ACCORDION-INFR-119
# MOBILE_TAPMIN: minimum finger tap-target size = 44pt at this 3x device
# (44 * 3 = 132px), per the iOS HIG (Android's 48dp is comparable).  Used
# to floor interactive row/strip heights in mobile mode.
MOBILE_TAPMIN:    con 132;
MOBILE_HEADERH:   con 132;       # task bar height in mobile mode (room for a prominent logo)
MOBILE_TITLEBARH: con MOBILE_TAPMIN;  # per-zone title bar = one tap target tall

# nslistener process ID — killed and respawned on activity switch
nslistenerpid := -1;
nslock: chan of int;	# nslistener has it while other locks may be its: it is killed only without

# Zone channels
convMouseCh: chan of ref Pointer;
convKbdCh:   chan of int;
convEvCh:    chan of string;
convRszCh:   chan of ref Draw->Image;

presMouseCh: chan of ref Pointer;

ctxMouseCh: chan of ref Pointer;
ctxEvCh:    chan of string;
ctxRszCh:   chan of ref Draw->Image;

# Context zone expand/restore request channel
ctxreqch: chan of string;

# Preswmloop resize channel (sends new pres zone rect when window resizes)
presRszCh: chan of Rect;

# Loaded lucipres module ref (for event delivery)
lucipres_g: LuciPres;

# Header event channel (status/label only)
luciStatusCh: chan of string;

# Main trigger for header redraws
uievent: chan of int;

# Quit/resize pseudo-buttons
M_RESIZE: con 1 << 5;
M_QUIT:   con 1 << 6;

# Shared cmouse for eventproc → mainloop
cmouse: chan of ref Pointer;
zpointer: Pointer;

# The keyboard on the screen (wm/osk -s): a client of a window server
# of its own, given a strip along the bottom of the screen when it asks
# to be docked; the zones are laid out above it.  Its touches are its
# own and move no focus: what it types arrives as any keyboard's does
# (kbdproc), for whichever zone or app has the keyboard.
dockh := 0;			# the height it asked for; 0: no strip
dockr: Rect;			# the strip, while there is one
dockscr: ref Screen;
dockclient: ref Client;
dockgrab := 0;			# a press began in the strip

# Screen/sub-image globals — must be module-level to prevent GC.
# When a Screen is GC'd the draw kernel refills its background area with the
# parent screen's fill color (White from wmclient putimage).  The separator
# pixels between zone sub-images ARE that background area, so GC → white lines.
mainscr: ref Screen;
pressubimg: ref Image;
presscr: ref Screen;
convimg: ref Image;
ctximg: ref Image;
# Title-bar sub-images for the mobile accordion. Allocated on mainscr
# and raised above all three zone images so their content is never
# occluded — pressubimg's invariant rect overlaps title positions in
# some expansion states. Reallocated on every toggle since title y
# positions vary with expanded_zone. Host no child windows so
# reallocation is safe.
titleconv_img: ref Image;	# Chat title
titlepres_img: ref Image;	# Workspace title
titlectx_img:  ref Image;	# Context title
# mainwin.r at the last FULL layout (sub-image recreation).  In the mobile
# accordion a zone toggle leaves geometry unchanged, so handleresize() can
# skip the destructive recreate and just re-z-order — see INFR-137.
lastlaidout: Rect;

nomod(s: string)
{
	sys->fprint(stderr, "lucifer: can't load %s: %r\n", s);
	raise "fail:load";
}

usage()
{
	sys->fprint(stderr, "Usage: lucifer [-m mountpoint]\n");
	raise "fail:usage";
}

# --- init ---

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	stderr = sys->fildes(2);
	initallowed();

	# KLUDGE-MOBILE-ACCORDION-INFR-119 — mobile-mode detection.
	# boot-mobile.sh sets infmobile=1 in the shell that exec's us.
	# Remove this block + everything else tagged INFR-119 when the
	# split-zones + pager refactor lands.
	mobenv := readfile("/env/infmobile");
	if(mobenv != nil && strip(mobenv) == "1") {
		touch = 1;
		tabenv := readfile("/env/inftablet");
		tablet = tabenv != nil && strip(tabenv) == "1";
		sys->fprint(stderr, "lucifer: touch=1 tablet=%d\n", tablet);
	}

	buildstamp := readfile("/lib/lucifer/buildstamp");
	if(buildstamp == nil || buildstamp == "")
		buildstamp = "dev";
	else
		buildstamp = strip(buildstamp);
	sys->fprint(sys->fildes(1), "lucifer: INIT BUILD=%s\n", buildstamp);
	sys->fprint(sys->fildes(2), "lucifer: INIT BUILD=%s\n", buildstamp);
	{
		hse := sys->open("/dev/hoststderr", Sys->OWRITE);
		if(hse != nil)
			sys->fprint(hse, "lucifer: INIT BUILD=%s (hoststderr)\n", buildstamp);
	}

	draw = load Draw Draw->PATH;
	if(draw == nil)
		nomod(Draw->PATH);

	wmclient = load Wmclient Wmclient->PATH;
	if(wmclient == nil)
		nomod(Wmclient->PATH);
	wmclient->init();

	arg := load Arg Arg->PATH;
	if(arg == nil)
		nomod(Arg->PATH);
	arg->init(args);

	mountpt = "/mnt/ui";
	while((o := arg->opt()) != 0)
		case o {
		'm' =>	mountpt = arg->earg();
		* =>	usage();
		}
	arg = nil;

	# Create main window
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	display = ctxt.display;

	buts := Wmclient->Appl;
	if(ctxt.wm == nil)
		buts = Wmclient->Plain;
	win = wmclient->window(ctxt, "Lucifer", buts);
	wmclient->win.reshape(((0, 0), (win.displayr.size())));
	wmclient->win.onscreen("place");
	wmclient->win.startinput("kbd"::"ptr"::nil);
	mainwin = win.image;

	# Allocate colors from theme
	lucitheme_g = load Lucitheme Lucitheme->PATH;
	if(lucitheme_g == nil) {
		sys->fprint(stderr, "lucifer: cannot load lucitheme: %r\n");
		return;
	}
	th := lucitheme_g->gettheme();
	setcols(th);

	# Load fonts
	mainfont = Font.open(display, "/fonts/combined/go.14.font");
	if(mainfont == nil)
		mainfont = Font.open(display, "*default*");
	if(mainfont == nil) {
		sys->fprint(stderr, "lucifer: cannot load any font\n");
		return;
	}
	monofont = Font.open(display, "/fonts/combined/gomono.14.font");
	if(monofont == nil)
		monofont = mainfont;

	# Load menu module
	menumod = load Menu Menu->PATH;
	if(menumod != nil)
		menumod->init(display, mainfont);

	# Soft-keyboard helper (INFR-166). Non-fatal if absent on a
	# stripped build — reqkbd's legacy "kbd ontop / off" path keeps
	# working without the rect override.
	softkbd = load Softkbd Softkbd->PATH;
	if(softkbd != nil)
		softkbd->init();

	# Load logo (skip on Windows — readpng hangs due to inflate filter issue)
	emuhost := readfile("/env/emuhost");
	if(emuhost != nil)
		emuhost = strip(emuhost);
	if(emuhost != "Nt") {
		# Load logo — use theme-specific variant if available
		bufio := load Bufio Bufio->PATH;
		if(bufio != nil) {
			readpng := load RImagefile RImagefile->READPNGPATH;
			remap := load Imageremap Imageremap->PATH;
			if(readpng != nil && remap != nil) {
				readpng->init(bufio);
				remap->init(display);
				logopath := "/lib/lucifer/logo.png";
				themename := readfile("/lib/lucifer/theme/current");
				if(themename != nil) {
					themename = strip(themename);
					if(themename != "brimstone" && themename != "") {
						tpath := "/lib/lucifer/logo-" + themename + ".png";
						tfd := sys->open(tpath, Sys->OREAD);
						if(tfd != nil)
							logopath = tpath;
					}
				}
				fd := bufio->open(logopath, Bufio->OREAD);
				if(fd != nil) {
					(raw, nil) := readpng->read(fd);
					if(raw != nil)
						(logoimg, nil) = remap->remap(raw, display, 0);
				}
				if(logoimg == nil)
					sys->fprint(stderr, "lucifer: warning: could not load logo from %s\n", logopath);
			}
		}
	}

	# Read current activity
	s := readfile(mountpt + "/activity/current");
	if(s != nil)
		actid = strtoint(strip(s));
	if(actid >= 0) {
		loadlabel();
		loadstatus();
	}
	tilelock = chan[1] of int;
	tilelock <-= 1;			# initially unlocked
	tiles = array[8] of ref TileInfo;
	loadtiles();

	# Allocate channels
	cmouse      = chan of ref Pointer;
	uievent     = chan[1] of int;
	luciStatusCh= chan[1] of string;

	convMouseCh = chan[16] of ref Pointer;
	# Room for what arrives all at once: an utterance dictated (dictate(1)
	# writes its words to /dev/keyboard in one write) or a paste.  The
	# key router does not wait for the conversation (a send that would
	# block is dropped), and with 16 here a dictated sentence reached the
	# chat as its first 17 characters: "What is the batte".
	convKbdCh   = chan[4096] of int;
	convEvCh    = chan[16] of string;
	convRszCh   = chan[1] of ref Draw->Image;

	presMouseCh = chan[16] of ref Pointer;
	presRszCh   = chan[1] of Rect;

	ctxMouseCh  = chan[16] of ref Pointer;
	ctxEvCh     = chan[4] of string;
	ctxRszCh    = chan[1] of ref Draw->Image;
	ctxreqch    = chan[1] of string;
	switchch    = chan[1] of int;

	# Layout zones and allocate sub-images + wmsrv
	r := mainwin.r;
	chooselayout(r);
	if(!mobile)	# chooselayout says only when the accordion is chosen
		sys->fprint(stderr, "lucifer: layout columns (%dx%d)\n", r.dx(), r.dy());
	(convr, presr, ctxr) := zonerects(r);
	preszone = presr;

	# Main screen — needed to create sub-windows
	mainscr = Screen.allocate(mainwin, bgcol, 0);
	mainwin.draw(mainwin.r, mainscr.fill, nil, mainscr.fill.r.min);

	# Sub-images for conv and ctx zones
	convimg = mainscr.newwindow(convr, Draw->Refbackup, Draw->Nofill);
	ctximg  = mainscr.newwindow(ctxr,  Draw->Refbackup, Draw->Nofill);

	# Mobile accordion: allocate the three title-bar sub-images before
	# the first drawchrome so they exist when drawchrome paints into them.
	# handleresize() does the same in its full and cheap paths, but the
	# initial boot path here calls drawchrome directly without going via
	# handleresize, so the first frame would otherwise drop the titles.
	if(mobile)
		alloctitleimgs();

	# Draw initial chrome (header, separators, background)
	drawchrome(r);

	# Presentation zone backing image and Screen (shared across all tasks)
	pressubimg = mainscr.newwindow(presr, Draw->Refbackup, Draw->Nofill);
	presscr = Screen.allocate(pressubimg, bgcol, 0);

	# Publish pressubimg by name so namedimage() works cross-connection
	pressubimg.name("lucifer-pres", 1);

	# The three mobile zones overlap on the full body rect; pressubimg was
	# created last (on top), so raise the actually-expanded zone now —
	# otherwise the Workspace covers Chat at boot.  Record the geometry so
	# the first zone toggle takes handleresize()'s cheap re-z-order path.
	topexpandedzone();
	lastlaidout = r;

	# Initialize per-task presentation array
	taskpres = array[MAXTASKPRES] of ref TaskPres;
	ntaskpres = 0;

	# Create per-task wmsrv for activity 0 (Main)
	tp0 := newtaskpres(0);
	if(tp0 == nil)
		raise "fail:cannot create task pres for Main";
	curtaskpres = tp0;

	# Set module-level wmsrv to activity 0's instance.  Client methods
	# (top, bottom, setimage, etc.) are dispatched through the module
	# that 'Client: import wmsrv' references.  That module must have
	# sys/draw loaded (via init), or method calls crash with
	# "module not loaded".
	wmsrv = tp0.wmsrvmod;

	# Set legacy aliases from curtaskpres (for un-migrated code paths)
	wmchan = tp0.wmchan;
	appslots = tp0.appslots;
	nappslots = tp0.nappslots;
	activeappid = tp0.activeappid;
	pendingtokens = tp0.pendingtokens;
	pendingids = tp0.pendingids;
	npendingtokens = tp0.npendingtokens;
	applock = tp0.applock;
	presRszCh = tp0.rszch;

	# Draw->Contexts for lucipres and presrender: the shared screen, and
	# each its own channel to the task's wmsrv, through infrawmrelay, so
	# preswmloop can tell the two apart whichever joins first.
	lucipreswm := chan of (string, chan of (string, ref Wmcontext));
	presrenderwm := chan of (string, chan of (string, ref Wmcontext));
	spawn infrawmrelay("lucipres", lucipreswm, tp0.wmchan);
	spawn infrawmrelay("presrender", presrenderwm, tp0.wmchan);

	# Activity 0's join/req are the main preswmloop channels.
	# New tasks relay their events into these via joinrelay/reqrelay.
	mainjoin = tp0.join;
	mainreq = tp0.req;

	# Spawn single preswmloop for all tasks
	spawn preswmloop(presscr, presr, presMouseCh, mainjoin, mainreq, tp0.rszch);

	# Load and spawn zone modules
	luciconv := load LuciConv LuciConv->PATH;
	if(luciconv == nil)
		nomod(LuciConv->PATH);

	lucictx := load LuciCtx LuciCtx->PATH;
	if(lucictx == nil)
		nomod(LuciCtx->PATH);

	lucipres := load LuciPres LuciPres->PATH;
	if(lucipres == nil)
		nomod(LuciPres->PATH);
	lucipres_g = lucipres;
	# Give lucipres the shared presscr for top-most menu overlays.
	lucipres_g->setpresscr(presscr);

	# Spawn zone goroutines
	spawn luciconv->init(convimg, display, mainfont, monofont,
		mountpt, actid, convMouseCh, convKbdCh, convEvCh, convRszCh);

	spawn lucictx->init(ctximg, display, mainfont,
		mountpt, actid, ctxMouseCh, ctxEvCh, ctxRszCh, ctxreqch);

	spawn lucipres->init(ref Draw->Context(display, presscr, lucipreswm),
		"lucipres" :: mountpt :: string actid :: nil);

	# Presrender: the content renderer, a peer wmclient window that draws
	# the currently-centered CONTENT artifact.  It may join before
	# lucipres: preswmloop knows each by its token, not by the order of
	# the joins.  No artid arg means it follows "current".  Its z-order is
	# managed by enforcepreszorder() like an app window.
	presrender_g = load Presrender Presrender->PATH;
	if(presrender_g == nil)
		nomod(Presrender->PATH);
	spawn presrender_g->init(ref Draw->Context(display, presscr, presrenderwm),
		"presrender" :: mountpt :: string actid :: nil);

	# Spawn event handlers
	spawn eventproc();
	spawn mouseproc();
	spawn kbdproc();
	startosk();
	nslock = chan[1] of int;
	nslock <-= 1;
	if(actid >= 0)
		startnslistener();
	spawn globallistener();
	spawn themewatcher();
	blinkwake = chan[1] of int;
	spawn tileblinker();
	spawn micwatcher();
	spawn commandwatcher();

	# Main loop (header redraws + quit/resize)
	mainloop();
}

# --- Zone layout ---

# The task bar's height: taller on a touch screen, for the tiles' sake.
headerheight(): int
{
	if(touch)
		return MOBILE_HEADERH;
	return 40;
}

# Choose the layout for a screen of r's shape (see touch above).  When it
# changes, what the old one kept is let go: the accordion's title bars,
# and the geometry that lets a zone toggle skip the full layout.
chooselayout(r: Rect)
{
	m := touch && !(tablet && r.dx() > r.dy());
	if(m == mobile)
		return;
	mobile = m;
	titleconv_img = nil;
	titlepres_img = nil;
	titlectx_img = nil;
	lastlaidout = Rect((0, 0), (0, 0));
	how := "columns";
	if(mobile)
		how = "accordion";
	sys->fprint(stderr, "lucifer: layout %s (%dx%d)\n", how, r.dx(), r.dy());
}

zonerects(r: Rect): (Rect, Rect, Rect)
{
	if(mobile) {
		# True single-open accordion. Order top-to-bottom: Context,
		# Workspace, Chat (the user confirmed this on 2026-05-28;
		# Chat at the bottom anchors the input/mic/Send row to the
		# thumb-natural edge). The expanded zone's body fills the
		# slot between its own title bar and the next title bar (or
		# the screen edge); collapsed titles stack tight.
		#
		# Preserving app windows (INFR-137): pressubimg's rect is
		# INVARIANT — always presmaxr = Workspace's body slot when
		# expanded. presscr lives on it; child app windows live on
		# presscr; nothing gets reallocated when the accordion
		# toggles. convimg and ctximg are reallocated freely since
		# they host no child windows. Title bars draw to dedicated
		# sub-images (titleconv_img / titlepres_img / titlectx_img)
		# raised above all zone images by topexpandedzone so they're
		# never occluded by the zone they overlap.
		headerh := MOBILE_HEADERH;
		titleh  := MOBILE_TITLEBARH;
		bodytop := r.min.y + headerh + 1;
		bodybot := r.max.y;

		# Title-bar y positions by expansion state.
		case expanded_zone {
		0 =>		# Chat expanded — bottom slot
			mobile_ctx_title_y  = bodytop;
			mobile_pres_title_y = bodytop + titleh;
			mobile_conv_title_y = bodytop + 2 * titleh;
		1 =>		# Workspace expanded — middle slot
			mobile_ctx_title_y  = bodytop;
			mobile_pres_title_y = bodytop + titleh;
			mobile_conv_title_y = bodybot - titleh;
		* =>		# 2: Context expanded — top slot
			mobile_ctx_title_y  = bodytop;
			mobile_pres_title_y = bodybot - 2 * titleh;
			mobile_conv_title_y = bodybot - titleh;
		}

		# Mobile mode disables x-based mouse routing — mouseproc
		# reads mobile_*_title_y to dispatch taps.
		pres_zone_minx = -1;
		pres_zone_maxx = -1;
		ctx_zone_minx  = -1;

		# Invariant pressubimg rect = Workspace's body slot when
		# expanded (INFR-137).
		presmaxr := Rect((r.min.x, bodytop + 2 * titleh),
				 (r.max.x, bodybot - titleh));

		# 1×1 placeholder for collapsed conv/ctx — never visible.
		placerect := Rect((r.min.x, bodytop),
				  (r.min.x + 1, bodytop + 1));

		sys->fprint(sys->fildes(2),
			"lucifer/accordion: zonerects expanded=%d bodytop=%d bodybot=%d titleh=%d ctx_y=%d pres_y=%d conv_y=%d\n",
			expanded_zone, bodytop, bodybot, titleh,
			mobile_ctx_title_y, mobile_pres_title_y, mobile_conv_title_y);

		case expanded_zone {
		0 =>
			convr := Rect((r.min.x, mobile_conv_title_y + titleh),
				      (r.max.x, bodybot));
			return (convr, presmaxr, placerect);
		1 =>
			return (placerect, presmaxr, placerect);
		* =>
			ctxr := Rect((r.min.x, mobile_ctx_title_y + titleh),
				     (r.max.x, mobile_pres_title_y));
			return (placerect, presmaxr, ctxr);
		}
	}

	# Desktop: classic three-column.
	headerh := headerheight();
	zonety := r.min.y + headerh + 1;
	w := r.dx();
	convw := w * conv_pct / 100;
	presw := w * pres_pct / 100;

	convx := r.min.x;
	presx := convx + convw;
	ctxx  := presx + presw;

	# Record for mouse routing (used by mouseproc)
	pres_zone_minx = presx + 1;
	pres_zone_maxx = ctxx;
	ctx_zone_minx  = ctxx + 1;

	# Zones tile the full area below the separator with no gaps.
	# Separator pixels at exactly presx and ctxx (1px wide) are drawn by
	# drawchrome and are NOT part of any zone rect.  Every other pixel is in
	# exactly one zone sub-window, so nothing is ever left unpainted/White.
	convr := Rect((convx,     zonety), (presx,     r.max.y));
	presr := Rect((presx + 1, zonety), (ctxx,      r.max.y));
	ctxr  := Rect((ctxx + 1,  zonety), (r.max.x,   r.max.y));
	return (convr, presr, ctxr);
}

# --- Theme reload ---

# The theme's colours, and the text that reads on each fill a tile is
# drawn in (a status colour is a fill, not a ground for any text).
setcols(th: ref Lucitheme->Theme)
{
	bgcol    = display.color(th.bg);
	bordercol= display.color(th.border);
	headercol= display.color(th.header);
	accentcol= display.color(th.accent);
	textcol  = display.color(th.text);
	dimcol   = display.color(th.dim);
	yellowcol= display.color(th.yellow);
	redcol   = display.color(th.red);
	greencol = display.color(th.green);
	redtextcol = display.color(lucitheme_g->readable(th.text, th.red));
	yellowtextcol = display.color(lucitheme_g->readable(th.header, th.yellow));
	accenttextcol = display.color(lucitheme_g->readable(th.header, th.accent));
}

reloadtheme()
{
	if(lucitheme_g == nil)
		return;
	th := lucitheme_g->gettheme();
	setcols(th);
	# the tiles' menu too, as luciconv's, lucictx's and lucipres's are
	if(menumod != nil)
		menumod->retheme(display);
	# Reload logo variant for the new theme
	reloadlogo();
}

reloadlogo()
{
	bufio := load Bufio Bufio->PATH;
	if(bufio == nil)
		return;
	readpng := load RImagefile RImagefile->READPNGPATH;
	remap := load Imageremap Imageremap->PATH;
	if(readpng == nil || remap == nil)
		return;
	readpng->init(bufio);
	remap->init(display);
	logopath := "/lib/lucifer/logo.png";
	themename := readfile("/lib/lucifer/theme/current");
	if(themename != nil) {
		themename = strip(themename);
		if(themename != "brimstone" && themename != "") {
			tpath := "/lib/lucifer/logo-" + themename + ".png";
			tfd := sys->open(tpath, Sys->OREAD);
			if(tfd != nil)
				logopath = tpath;
		}
	}
	fd := bufio->open(logopath, Bufio->OREAD);
	if(fd != nil) {
		(raw, nil) := readpng->read(fd);
		if(raw != nil)
			(logoimg, nil) = remap->remap(raw, display, 0);
	}
	logobig = nil;	# rebuild the enlarged mobile copy for the new theme
}

# Mobile-only: nearest-neighbour upscale of the header logo so it reads
# on the taller mobile header. draw() can't scale, so resample via
# read/writepixels. Called lazily from the draw path (cached in logobig)
# and never on desktop. Returns src unchanged on any problem.
biglogo(src: ref Image): ref Image
{
	if(src == nil || display == nil)
		return src;
	sw := src.r.dx();
	sh := src.r.dy();
	bpp := src.depth / 8;
	if(sw <= 0 || sh <= 0 || bpp <= 0)
		return src;
	# target ~75% of the mobile header height, at least 3x.
	f := (MOBILE_HEADERH * 3 / 4) / sh;
	if(f < 3)
		f = 3;
	dw := sw * f;
	dh := sh * f;
	dst := display.newimage(Rect((0,0),(dw,dh)), src.chans, 0, Draw->Black);
	if(dst == nil)
		return src;
	srow := array[sw * bpp] of byte;
	drow := array[dw * bpp] of byte;
	for(sy := 0; sy < sh; sy++) {
		sr := Rect((src.r.min.x, src.r.min.y + sy),
			(src.r.max.x, src.r.min.y + sy + 1));
		if(src.readpixels(sr, srow) <= 0)
			return src;	# can't read the source; leave logo unscaled
		for(sx := 0; sx < sw; sx++) {
			so := sx * bpp;
			for(fx := 0; fx < f; fx++) {
				dbo := (sx*f+fx)*bpp;
				drow[dbo :] = srow[so : so+bpp];	# copies bpp elems
			}
		}
		for(fy := 0; fy < f; fy++)
			dst.writepixels(Rect((0, sy*f+fy), (dw, sy*f+fy+1)), drow);
	}
	return dst;
}

# --- Header / chrome drawing ---

drawchrome(r: Rect)
{
	# Only clear and redraw the header area — never clear zone areas.
	# The full-window clear would blank all zone sub-images and leave them
	# black until the next user interaction triggers a zone redraw.
	headerh := headerheight();
	headerr := Rect((r.min.x, r.min.y), (r.max.x, r.min.y + headerh));
	mainwin.draw(headerr, headercol, nil, (0, 0));

	if(mainfont != nil) {
		# Accent bar (4px left edge)
		mainwin.draw(Rect((r.min.x, r.min.y), (r.min.x + 4, r.min.y + headerh)),
			accentcol, nil, (0, 0));

		# Logo
		textx := r.min.x + 16;
		if(logoimg != nil) {
			# Mobile: draw an enlarged copy (built once, cached in
			# logobig). Desktop draws the logo at native size.
			limg := logoimg;
			if(touch) {
				if(logobig == nil)
					logobig = biglogo(logoimg);
				limg = logobig;
			}
			lw := limg.r.dx();
			lh := limg.r.dy();
			logoy := headerr.min.y + (headerh - lh) / 2;
			logodst := Rect((textx, logoy), (textx + lw, logoy + lh));
			mainwin.draw(logodst, limg, nil, (0, 0));
			textx = textx + lw + 8;
		}

		# Task tiles — scrollable strip after logo.
		# In mobile mode the header is much taller (MOBILE_HEADERH)
		# and we want the tiles big enough to be thumb-tappable.
		# KLUDGE-MOBILE-ACCORDION-INFR-119.
		tileh := 28;
		tilepad := 8;	# horizontal text padding per side
		tilegap := 4;	# gap between tiles
		if(touch) {
			# Fill most of the header so the tile is a ~44pt tap target
			# (MOBILE_HEADERH is 132 = 44pt; leave a thin margin).
			tileh = MOBILE_HEADERH - 12;
			tilepad = 20;
			tilegap = 12;
		}
		tiley := headerr.min.y + (headerh - tileh) / 2;
		tilestripx := textx;	# start of tile strip (after logo)
		logox1 = textx;
		# the microphone, at the right, while there is speech
		stripend := r.max.x;
		if(micstate != nil) {
			micx0 = r.max.x - headerh;
			stripend = micx0;
		} else
			micx0 = -1;

		if(ntiles > 0) {
			tx := tilestripx - tilescrollx;
			for(i := 0; i < ntiles; i++) {
				t := tiles[i];
				tlabel := t.label;
				if(tlabel == nil || tlabel == "")
					tlabel = string t.id;
				# Show tool name on the active tile during execution
				istool := t.status != nil && t.status != "" &&
					t.status != "idle" && t.status != "working" &&
					t.status != "done" && t.status != "complete";
				if(istool)
					tlabel += " · " + t.status;
				tw := mainfont.width(tlabel) + tilepad * 2;
				mintw := 60;
				if(touch)
					mintw = 140;	# thumb-target minimum
				if(tw < mintw)
					tw = mintw;

				# Cache position for mouse hit testing (screen coords)
				t.x = tx;
				t.w = tw;

				# Only draw if visible in the strip
				if(tx + tw > tilestripx && tx < stripend) {
					# Determine tile colors
					tilefg: ref Image;
					tilebg: ref Image;

					if(t.urgency > 0 && blinkon) {
						# Blinking urgency state
						if(t.urgency >= 2) {
							tilebg = redcol;
							tilefg = redtextcol;
						} else {
							tilebg = yellowcol;
							tilefg = yellowtextcol;
						}
					} else if(t.id == actid) {
						# Active tile: accent background
						tilebg = accentcol;
						tilefg = accenttextcol;
					} else if(t.status == "working" || istool) {
						# Working tile (or executing a tool): accent underline
						tilebg = headercol;
						tilefg = textcol;
					} else if(t.status == "done") {
						tilebg = headercol;
						tilefg = greencol;
					} else {
						# Normal/idle tile
						tilebg = headercol;
						tilefg = dimcol;
					}

					# Draw tile background
					tiler := Rect((tx, tiley), (tx + tw, tiley + tileh));
					mainwin.draw(tiler, tilebg, nil, (0, 0));

					# Draw 1px border for non-active tiles
					if(t.id != actid || (t.urgency > 0 && blinkon)) {
						mainwin.draw(Rect((tx, tiley), (tx + tw, tiley + 1)), bordercol, nil, (0, 0));
						mainwin.draw(Rect((tx, tiley + tileh - 1), (tx + tw, tiley + tileh)), bordercol, nil, (0, 0));
						mainwin.draw(Rect((tx, tiley), (tx + 1, tiley + tileh)), bordercol, nil, (0, 0));
						mainwin.draw(Rect((tx + tw - 1, tiley), (tx + tw, tiley + tileh)), bordercol, nil, (0, 0));
					}

					# Working tile: accent bottom border
					if((t.status == "working" || istool) && t.id != actid)
						mainwin.draw(Rect((tx, tiley + tileh - 2), (tx + tw, tiley + tileh)), accentcol, nil, (0, 0));

					# Draw label text centered in tile
					textw := mainfont.width(tlabel);
					ltx := tx + (tw - textw) / 2;
					lty := tiley + (tileh - mainfont.height) / 2;
					mainwin.text((ltx, lty), tilefg, (0, 0), mainfont, tlabel);
				}

				tx += tw + tilegap;
			}
			# Cache total tile width for scroll cap
			totalw := tx - (tilestripx - tilescrollx);
			visiblew := stripend - tilestripx;
			if(totalw > visiblew)
				tiletotalw = totalw - visiblew;
			else
				tiletotalw = 0;
		} else {
			tiletotalw = 0;
			# No tiles: fall back to simple title text
			title := brandname();
			if(actlabel != nil && actlabel != "")
				title += " | " + actlabel;
			if(actstatus != nil && actstatus != "" && actstatus != "idle")
				title += " [" + actstatus + "]";
			texty := headerr.min.y + (headerh - mainfont.height) / 2;
			mainwin.text((textx, texty), textcol, (0, 0), mainfont, title);
		}
	}

	if(micx0 >= 0)
		drawmic(Rect((micx0, headerr.min.y), (r.max.x, headerr.max.y)));

	# Header/zone separator — drawn with headercol so it blends with the
	# header bar above instead of standing out as a brighter line.
	zonety := r.min.y + headerh + 1;
	mainwin.draw(Rect((r.min.x, zonety - 1), (r.max.x, zonety)), headercol, nil, (0, 0));

	if(mobile) {
		# KLUDGE-MOBILE-ACCORDION-INFR-119 — three tappable title
		# bars at known y-coordinates (computed by zonerects()).
		# Title bar label tells the user what's collapsed; a small
		# chevron hints at tap-to-expand. The expanded zone's title
		# bar uses accentcol for the chevron so the eye can find
		# which view is open.
		drawmobiletitle(titlectx_img,  "Context",   expanded_zone == 2);
		drawmobiletitle(titlepres_img, "Workspace", expanded_zone == 1);
		drawmobiletitle(titleconv_img, "Chat",      expanded_zone == 0);
	} else {
		# Desktop: vertical separator lines at presx and ctxx.
		w := r.dx();
		convw := w * conv_pct / 100;
		presw := w * pres_pct / 100;
		presx := r.min.x + convw;
		ctxx  := presx + presw;
		mainwin.draw(Rect((presx, zonety), (presx + 1, r.max.y)), headercol, nil, (0, 0));
		mainwin.draw(Rect((ctxx,  zonety), (ctxx + 1,  r.max.y)), headercol, nil, (0, 0));
	}

	mainwin.flush(Draw->Flushnow);
}

#
# The microphone: speech(4)'s talk, shown and switched.  Dim while off,
# red while on, yellow while it listens for the wake phrase (an opt-in
# setting: talk reads "off wake"), and on the accent while an agent
# waits for an answer (talk reads "off asked").  A command said after
# the wake phrase is the current activity's next message.
#

micstate: string;	# talk's state; nil while there is no speech
micx0 := -1;		# where the microphone's square begins, -1 if not drawn
speechdir := "/mnt/speech";

drawmic(r: Rect)
{
	mainwin.draw(r, headercol, nil, (0, 0));
	col := dimcol;
	if(hasprefix(micstate, "on"))
		col = redcol;
	else if(mickey != nil && mickey->state() == Mickey->Waiting && !contains(micstate, "asked"))
		col = accentcol;	# what was said is being made words
	else if(contains(micstate, "wake") && !contains(micstate, "asked"))
		col = yellowcol;
	else if(contains(micstate, "asked")) {
		# something wants an answer: the square lit
		pad := r.dy() / 8;
		mainwin.draw(r.inset(pad), accentcol, nil, (0, 0));
		col = headercol;
	}
	if(icon == nil) {
		icon = load Icon Icon->PATH;
		if(icon != nil && icon->init(display) != nil)
			icon = nil;
	}
	if(icon == nil)
		return;
	size := r.dy() * 5 / 8;
	(m, nil) := icon->mask("microphone", size);
	if(m == nil)
		return;
	o := Point(r.min.x + (r.dx() - size) / 2, r.min.y + (r.dy() - size) / 2);
	mainwin.draw(Rect(o, o.add((size, size))), col, m, (0, 0));
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i + len t] == t)
			return 1;
	return 0;
}

# talk's state, read as it changes (each read waits for a change); while
# there is no speech, looked for again now and then
micwatcher()
{
	b := array[64] of byte;
	for(;;) {
		fd := sys->open(speechdir + "/talk", Sys->OREAD);
		while(fd != nil && (n := sys->read(fd, b, len b)) > 0) {
			micstate = strip(string b[0:n]);
			alt { uievent <-= 1 => ; * => ; }
		}
		if(micstate != nil) {
			micstate = nil;
			alt { uievent <-= 1 => ; * => ; }
		}
		sys->sleep(5000);
	}
}

# commands said after the wake phrase (speech's listen: "command
# words"), each the current activity's message, as if typed and sent
commandwatcher()
{
	b := array[8192] of byte;
	for(;;) {
		fd := sys->open(speechdir + "/listen", Sys->OREAD);
		part := "";
		while(fd != nil && (n := sys->read(fd, b, len b)) > 0) {
			part += string b[0:n];
			for(;;) {
				i := 0;
				while(i < len part && part[i] != '\n')
					i++;
				if(i == len part)
					break;
				line := part[0:i];
				part = part[i+1:];
				if(hasprefix(line, "command ") && actid >= 0)
					writefile(sys->sprint("%s/activity/%d/conversation/input", mountpt, actid),
						line[len "command ":]);
			}
		}
		sys->sleep(5000);
	}
}

# The microphone is not a mode.  Held, it hears while it is held and
# what was said is sent when it is let go; tapped (or Ctrl+Space), it
# hears until the speaker pauses, and sends then; a tap while it is on
# ends it there.  What is heard is the current activity's next message,
# or the agent's answer if one asked.
mickey: Mickey;
micpressed := 0;	# the press on the microphone has not been let go

logox1 := 0;	# the header's logo ends here

# Settings as an app in the current activity's workspace, and the
# workspace shown (a phone shows one zone at a time)
opensettings()
{
	if(actid < 0)
		return;
	ctl := sys->sprint("%s/activity/%d/presentation/ctl", mountpt, actid);
	writetofile(ctl, "create id=settings type=app dis=/dis/wm/settings.dis label=Settings");
	writetofile(ctl, "center id=settings");
	if(mobile)
		setexpandedzone(1);
}

micdown(held: int, ms: int)
{
	if(micstate == nil)
		return;
	if(mickey == nil) {
		mickey = load Mickey Mickey->PATH;
		if(mickey == nil) {
			sys->fprint(sys->fildes(2), "lucifer: cannot load %s: %r\n", Mickey->PATH);
			return;
		}
		mickey->init(speechdir, uievent);
	}
	path: string;
	if(actid >= 0)
		path = sys->sprint("%s/activity/%d/conversation/input", mountpt, actid);
	mickey->down(held, path, ms);
}

micup(ms: int)
{
	if(mickey != nil)
		mickey->up(ms);
}

# KLUDGE-MOBILE-ACCORDION-INFR-119
# Draw a single mobile-mode zone title bar at the given y-coordinate.
# The bar is full-width × MOBILE_TITLEBARH, painted with headercol so
# it blends with the main header strip above. Label text on the left;
# chevron on the right ("v" when collapsed, "^" when expanded). The
# expanded bar's chevron is drawn in accentcol so the eye can find
# the currently open view at a glance.
drawmobiletitle(target: ref Image, label: string, expanded: int)
{
	if(target == nil) {
		sys->fprint(sys->fildes(2),
			"lucifer/accordion: drawmobiletitle(%s) called with nil target — title invisible\n",
			label);
		return;
	}
	titler := target.r;
	sys->fprint(sys->fildes(2),
		"lucifer/accordion: drawmobiletitle target.r=(%d,%d)-(%d,%d) label=%s expanded=%d\n",
		titler.min.x, titler.min.y, titler.max.x, titler.max.y,
		label, expanded);
	target.draw(titler, headercol, nil, (0, 0));
	# Bottom border separator
	target.draw(Rect((titler.min.x, titler.max.y - 1),
		(titler.max.x, titler.max.y)),
		bordercol, nil, (0, 0));
	if(mainfont != nil) {
		textx := titler.min.x + 24;
		texty := titler.min.y + (MOBILE_TITLEBARH - mainfont.height) / 2;
		target.text((textx, texty), textcol, (0, 0), mainfont, label);

		# Disclosure triangle ("twirl-down"): collapsed points right,
		# expanded points down (in accent colour). Drawn as a filled
		# polygon rather than a font glyph so it's a clear, suitably
		# large tap affordance (the 48px font ceiling is too small).
		# Mobile-only — this whole routine is the accordion path.
		ts := 40;	# triangle bounding box, px
		col := textcol;
		ty := titler.min.y + (MOBILE_TITLEBARH - ts) / 2;
		tx := titler.max.x - ts - 28;
		pts: array of Point;
		if(expanded) {
			col = accentcol;
			pts = array[] of { (tx, ty), (tx + ts, ty), (tx + ts / 2, ty + ts) };
		} else {
			pts = array[] of { (tx, ty), (tx, ty + ts), (tx + ts, ty + ts / 2) };
		}
		target.fillpoly(pts, ~0, col, (0, 0));
	}
	# Sub-image draws are buffered locally; flush so the title appears
	# at the same beat as the mainwin chrome flush.
	target.flush(Draw->Flushnow);
}

# KLUDGE-MOBILE-ACCORDION-INFR-119
# Switch which zone body is expanded. No-op if z is already the
# expanded zone. Kicks the mainloop into a full layout pass via a
# synthetic M_RESIZE pointer event so handleresize() runs and the
# zone modules get fresh sub-images.
# Request/hide the on-screen keyboard (touch builds) via /dev/consctl,
# which the SDL3 backend maps to SDL_StartTextInput/StopTextInput.
# Workspace text apps (editor/man/settings) fill the upper area, so we
# use "kbd ontop": raise the keyboard but keep the top pinned (don't
# slide the view up — a cursor near the top must not scroll off-screen).
# The chat input, at the very bottom, uses plain "kbd on" (luciconv) so
# SDL slides it above the keyboard.
reqkbd(on: int)
{
	if(!touch)
		return;
	if(softkbd != nil){
		if(on){
			# a shell's or an editor's words are not to be put right
			prose := 1;
			if(curtaskpres != nil)
				case curtaskpres.activeappid {
				"shell" or "sh" or "acme" or "xenith" =>
					prose = 0;
				}
			softkbd->mode(prose);
			softkbd->show(Softkbd->KEEPTOP);
		}else
			softkbd->show(Softkbd->HIDE);
		softkbd->clear_rect();
		return;
	}
	fd := sys->open("/dev/consctl", Sys->OWRITE);
	if(fd == nil)
		return;
	if(on) {
		sys->fprint(fd, "kbd ontop");
		# Keep the top pinned ("kbd ontop"); an app that knows where
		# its caret is (wm/shell) reports it with softkbd->set_rect and
		# SDL slides just that line above the keyboard.  Handing SDL the
		# whole zone instead (INFR-166) slid full-window text apps up
		# under the status bar.
		if(softkbd != nil)
			softkbd->clear_rect();
	} else {
		sys->fprint(fd, "kbd off");
		if(softkbd != nil)
			softkbd->clear_rect();
	}
}

# 1 if the focused activity's active workspace app subscribed to the
# keyboard or has a field typed into focused, else 0. Used to restore the
# keyboard when the Workspace zone is brought back on screen.
activeappwantskbd(): int
{
	if(curtaskpres == nil)
		return 0;
	return istextapp(curtaskpres.activeappid) || appkbdwant;
}

# A workspace app's Tk focus is on a field typed into ("kbd 1"): the
# keyboard on the screen comes back with the Workspace.
appkbdwant := 0;

# Whether a workspace app should auto-raise the soft keyboard when it
# becomes the active app. Many wm apps call startinput("kbd") as
# boilerplate without actually being text editors (about, fractals, …),
# so the kbd subscription is NOT a reliable signal — it popped the
# keyboard over non-text apps. Gate on a small allowlist of apps that own
# a full-window text area instead. (A form's fields raise it when one has
# Tk's focus: libtk sends "kbd 1", appkbdwant.) The artifact id is the
# app basename.
istextapp(id: string): int
{
	case id {
	"editor" or "shell" or "sh" or "man" or "acme" or "xenith" =>
		return 1;
	}
	return 0;
}

setexpandedzone(z: int)
{
	if(!mobile || z == expanded_zone)
		return;
	if(z < 0 || z > 2)
		return;
	expanded_zone = z;
	# Match the soft keyboard to the newly-shown zone (INFR-155):
	# entering the Workspace restores the keyboard if its focused app is a
	# text app; Chat and Context start hidden (the chat input re-requests
	# it when tapped). reqkbd no-ops off mobile.
	if(z == 1)
		reqkbd(activeappwantskbd());
	else
		reqkbd(0);
	p := zpointer;
	p.buttons = M_RESIZE;
	# Blocking send is required here. cmouse is unbuffered; the
	# previous non-blocking alt-with-default would silently drop
	# the M_RESIZE whenever the mainloop was still processing a
	# prior handleresize (e.g. when the user taps title bars in
	# quick succession). expanded_zone got updated, drawchrome
	# painted the new chevrons on the next mainloop iteration, but
	# handleresize never re-ran, so the zone sub-images stayed at
	# the previous expansion — Chat body would be empty after
	# tap → tap → tap-back-to-Chat. mouseproc happily blocks here
	# until mainloop drains; the wm pointer channel buffers
	# upstream so taps aren't lost.
	cmouse <-= ref p;
}

# --- The keyboard on the screen ---

Oskcmd: module
{
	init:	fn(ctxt: ref Draw->Context, args: list of string);
};

# startosk: wm/osk as the system's keyboard, if it is there and not
# turned off ($osk is "off"), in a strip of its own along the bottom.
# Its files are mounted at /mnt/osk here, before any app is launched,
# so every app's name space has them: softkbd(2) asks it to show
# itself for a text field.  It shows itself only with no keyboard of
# the machine's attached, and on a screen whose GUI does not say when a
# text field has the keyboard (a desktop's), once the screen is touched.
startosk()
{
	o := readfile("/env/osk");
	if(o != nil && strip(o) == "off")
		return;
	(ok, nil) := sys->stat("/dis/wm/osk.dis");
	if(ok < 0)
		return;
	dockwm := load Wmsrv Wmsrv->PATH;
	if(dockwm == nil)
		return;
	(dockchan, djoin, dreq) := dockwm->init("wmctl.osk");
	if(dockchan == nil)
		return;
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return;
	spawn dockloop(djoin, dreq);
	spawn runosk(dockchan, p[1]);
	spawn mountosk(p[0]);
}

runosk(wm: chan of (string, chan of (string, ref Draw->Wmcontext)), fd: ref Sys->FD)
{
	sys->pctl(Sys->FORKNS, nil);
	if(sys->bind("/chan/wmctl.osk", "/chan/wmctl", Sys->MREPL) < 0){
		sys->fprint(stderr, "lucifer: osk: bind: %r\n");
		return;
	}
	osk := load Oskcmd "/dis/wm/osk.dis";
	if(osk == nil){
		sys->fprint(stderr, "lucifer: osk: %r\n");
		return;
	}
	args := "osk" :: "-s" :: "-F" :: string fd.fd :: nil;
	if(touch)
		args = "osk" :: "-s" :: "-m" :: "-F" :: string fd.fd :: nil;
	osk->init(ref Draw->Context(display, nil, wm), args);
}

mountosk(fd: ref Sys->FD)
{
	if(sys->mount(fd, nil, "/mnt/osk", Sys->MREPL, nil) < 0)
		sys->fprint(stderr, "lucifer: osk: mount /mnt/osk: %r\n");
}

# the keyboard's window server: one client, its window the strip
dockloop(join: chan of (ref Client, chan of string), req: chan of (ref Client, array of byte, Sys->Rwrite))
{
	for(;;) alt {
	(c, rc) := <-join =>
		dockclient = c;
		rc <-= nil;
	(c, data, rc) := <-req =>
		if(rc == nil){
			# gone
			if(c == dockclient)
				dockclient = nil;
			c.remove();
			c.wins = nil;
			if(c.stop != nil)
				c.stop <-= 1;
			setdock(0);
			continue;
		}
		s := string data;
		n := len data;
		err: string;
		(nf, f) := sys->tokenize(s, " ");
		if(nf > 0)
		case hd f {
		"!reshape" or "!onscreen" =>
			ds := dockscr;
			if(dockh <= 0 || ds == nil){
				err = "not docked";
				break;
			}
			img := ds.newwindow(ds.image.r, Draw->Refbackup, Draw->Nofill);
			if(img == nil){
				err = "window creation failed";
				break;
			}
			c.setimage("app", img);
			c.top();
		"dock" =>
			if(nf != 3 || hd tl f != "bottom"){
				err = "usage: dock bottom height";
				break;
			}
			setdock(int hd tl tl f);
		"delete" =>
			c.setimage("app", nil);
		}
		if(err != nil)
			n = -1;
		alt { rc <-= (n, err) => ; * => ; }
	}
}

# the strip's height: the zones laid out again above it
setdock(h: int)
{
	if(h < 0)
		h = 0;
	if(h == dockh)
		return;
	dockh = h;
	p := zpointer;
	p.buttons = M_RESIZE;
	spawn kickresize(ref p);
}

kickresize(p: ref Pointer)
{
	cmouse <-= p;
}

# --- Per-task presentation zone management ---

# newtaskpres: create a per-task presentation zone with its own wmsrv,
# Screen, and preswmloop.  The wmsrv file2chan is named "wmctl.N" so
# apps launched via FORKNS can bind it to "/chan/wmctl" in their namespace.
newtaskpres(id: int): ref TaskPres
{
	tp := ref TaskPres;
	tp.actid = id;

	# Load fresh wmsrv instance (Dis module isolation = independent globals)
	tp.wmsrvmod = load Wmsrv Wmsrv->PATH;
	if(tp.wmsrvmod == nil) {
		sys->fprint(stderr, "lucifer: can't load wmsrv for task %d: %r\n", id);
		return nil;
	}
	# Activity 0 uses the well-known "wmctl" so lucipres (via wmlib) can
	# find it without a bind.  Child tasks use "wmctl.N" — apps launched
	# via FORKNS bind "wmctl.N" → "wmctl" in their namespace.
	wmname: string;
	if(id == 0)
		wmname = nil;	# default "wmctl"
	else
		wmname = "wmctl." + string id;
	(tp.wmchan, tp.join, tp.req) = tp.wmsrvmod->init(wmname);
	if(tp.wmchan == nil) {
		sys->fprint(stderr, "lucifer: wmsrv init failed for task %d\n", id);
		return nil;
	}
	mountwsys(tp.wmsrvmod, id);
	# Initialize app slot infrastructure
	tp.appslots = array[MAXAPPSLOTS] of ref AppSlot;
	tp.nappslots = 0;
	tp.activeappid = "";
	tp.pendingtokens = array[MAXTOKENPENDING] of int;
	tp.pendingids = array[MAXTOKENPENDING] of string;
	tp.npendingtokens = 0;
	tp.applock = chan[1] of int;
	tp.applock <-= 1;
	tp.rszch = chan of Rect;
	tp.preslooppid = -1;
	tp.done = chan of int;

	# Register in global task array, reusing a torn-down task's entry
	for(i := 0; i < ntaskpres; i++)
		if(taskpres[i] == nil)
			break;
	if(i < ntaskpres)
		taskpres[i] = tp;
	else if(ntaskpres < MAXTASKPRES) {
		taskpres[ntaskpres] = tp;
		ntaskpres++;
	}

	return tp;
}

# mountwsys: serve activity id's windows (wmsrv->wsys: <client>/window,
# read-only) at /mnt/wsys/<id> in the session namespace.  Agents reach
# their own activity's through the window tool, which nsconstruct narrows
# to /mnt/wsys/<id>; apps launched into an activity have /mnt/wsys hidden
# (launchappns).  Activity 0 runs no ordinary apps, only the delegating
# agent and a few listed ones.
mountwsys(m: Wmsrv, id: int)
{
	fd := m->wsys();
	if(fd == nil) {
		sys->fprint(stderr, "lucifer: wsys for activity %d: %r\n", id);
		return;
	}
	dir := "/mnt/wsys/" + string id;
	for(d := "/mnt/wsys" :: dir :: nil; d != nil; d = tl d) {
		(ok, nil) := sys->stat(hd d);
		if(ok < 0)
			sys->create(hd d, Sys->OREAD, Sys->DMDIR|8r755);
	}
	if(sys->mount(fd, nil, dir, Sys->MREPL, nil) < 0)
		sys->fprint(stderr, "lucifer: mount %s: %r\n", dir);
}

# joinrelay: forward join events from a task's wmsrv to the main preswmloop,
# until teardowntask says the task is gone.
joinrelay(tp: ref TaskPres, dst: chan of (ref Client, chan of string))
{
	for(;;) alt {
	j := <-tp.join =>
		dst <-= j;
	<-tp.done =>
		return;
	}
}

# reqrelay: forward req events from a task's wmsrv to the main preswmloop,
# until teardowntask says the task is gone.
reqrelay(tp: ref TaskPres, dst: chan of (ref Client, array of byte, Sys->Rwrite))
{
	for(;;) alt {
	r := <-tp.req =>
		dst <-= r;
	<-tp.done =>
		return;
	}
}

# teardowntask: end activity id's presentation state when the activity
# is deleted.  Its apps are asked to exit, then killed; its wmsrv, the
# relays into preswmloop and the /mnt/wsys/<id> mount go; the TaskPres
# entry is freed.  Activity 0 is the session's own and never goes.
# Runs in its own process: wmsrv->stop() waits on the wmsrv, which may
# be waiting on preswmloop.
teardowntask(id: int)
{
	if(id == 0)
		return;
	for(i := 0; i < ntaskpres; i++)
		if(taskpres[i] != nil && taskpres[i].actid == id)
			break;
	if(i == ntaskpres)
		return;
	tp := taskpres[i];
	taskpres[i] = nil;	# no new launches or joins find it
	if(curtaskpres == tp)
		curtaskpres = nil;

	# Ask each app to exit as wm/wm's Delete does, give them a moment,
	# then kill what is left.  Each app runs in its own process group
	# (launchappns), so killgrp takes only the app.
	<-tp.applock;
	pids: list of int;
	for(si := 0; si < tp.nappslots; si++) {
		a := tp.appslots[si];
		if(a == nil)
			continue;
		if(a.client != nil)
			spawn sendctlmsg(a.client.ctl, "exit");
		if(a.pid > 0)
			pids = a.pid :: pids;
	}
	tp.applock <-= 1;
	# each group's grpwait answers when it has gone; three seconds at most
	n := len pids;
	gone := chan[n] of int;
	for(pl := pids; pl != nil; pl = tl pl)
		spawn waitgrp(hd pl, gone);
	tick := chan of int;
	spawn timer(tick, 3000);
	while(n > 0)
		alt {
		<-gone =>
			n--;
		<-tick =>
			n = 0;
		}
	for(; pids != nil; pids = tl pids)
		writetofile(sys->sprint("/prog/%d/ctl", hd pids), "killgrp");

	tp.wmsrvmod->stop();
	tp.done <-= 1;
	tp.done <-= 1;
	sys->unmount(nil, "/mnt/wsys/" + string id);
	sys->remove("/mnt/wsys/" + string id);
	tp.wmsrvmod = nil;
}

# actdeleted: whether activity id has been deleted (luciuisrv keeps it,
# hidden, so its id isn't reused).
actdeleted(id: int): int
{
	st := readfile(sys->sprint("%s/activity/%d/status", mountpt, id));
	return st != nil && strip(st) == "hidden";
}

# waitgrp: send on gone when the process group numbered gid has no Prog
# left (at once if its leader has already gone).
waitgrp(gid: int, gone: chan of int)
{
	fd := sys->open(sys->sprint("/prog/%d/grpwait", gid), Sys->OREAD);
	if(fd != nil) {
		buf := array[32] of byte;
		sys->read(fd, buf, len buf);
	}
	gone <-= 1;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	alt { c <-= 1 => ; * => ; }
}

# setslotpid: record app id's main pid in its task's slot.
setslotpid(tp: ref TaskPres, id: string, pid: int)
{
	<-tp.applock;
	for(i := 0; i < tp.nappslots; i++)
		if(tp.appslots[i] != nil && tp.appslots[i].id == id)
			tp.appslots[i].pid = pid;
	tp.applock <-= 1;
}

# lookuptaskpres: find the TaskPres for a given activity ID.
lookuptaskpres(id: int): ref TaskPres
{
	for(i := 0; i < ntaskpres; i++)
		if(taskpres[i] != nil && taskpres[i].actid == id)
			return taskpres[i];
	return nil;
}

# --- preswmloop — mini WM for presentation zone ---
#
# Architecture:
#   preswmloop is a hand-rolled WM server for the presentation zone.  It multiplexes
#   exactly one wmsrv instance across two kinds of clients:
#
#   1. lucipres:
#      Gets the full zone rect.  Draws the tab strip + artifact content.
#      Always present; its window is at z-order bottom (z=1).
#      It and presrender (a content-area window) are spawned together
#      and either may join first, so neither is known by the order of
#      its join: infrawmrelay records the token each registers with.
#      Taking the first join for lucipres gave it presrender's window,
#      below the tab strip and under the app: no tabs over an app.
#
#   2. GUI app clients (one per app, known by their pending tokens):
#      Gets the content-area rect (below the tab strip) so the tab strip stays visible.
#      Each app window is allocated ONCE at first !reshape.
#      Visibility is controlled by Client.top() / Client.bottom() (z-order), never by
#      recreating windows.  Creating a new window via Screen.newwindow() for every
#      show/hide causes accumulating ghost windows (old windows linger under GC) that
#      overdraw lucipres content — this was the original "clock floating on mermaid" bug.
#
# Mouse routing:
#   Tab strip (top mainfont.height+13 pixels) → always lucipres (tab clicks/scrolls)
#   Content area → active app if one is showing, otherwise lucipres
#
# Keyboard routing:
#   Keyboard events go to the active app if mouse is in the pres zone and an app
#   is foregrounded, otherwise to the conv zone (convKbdCh).
#
# Resize:
#   handleresize() sends a new Rect on rszch.  preswmloop reallocates ALL client
#   windows (lucipres + every app slot).  This is correct but creates new windows
#   rather than resizing in-place — see newwindow() note above.
#   TODO: Screen.newwindow() returns a fresh window; old window should be explicitly
#         flushed (e.g. fill with bg color) before replace, to avoid resize flicker.
#
# Limitations (known fragile points):
#   - Only one wmsrv instance is shared by all apps; app context menus, iconify, etc.
#     are not meaningfully supported (all req messages get a generic OK reply).
#   - Token-to-ID pending map is bounded to 16 entries (more than enough for
#     concurrent launches).
#   - Client.hide() / Client.unhide() in wmsrv.b are empty stubs — never call them.

preswmloop(scr: ref Screen, zoner: Rect,
           presMouseCh: chan of ref Pointer,
           join: chan of (ref Client, chan of string),
           req:  chan of (ref Client, array of byte, Sys->Rwrite),
           rszch: chan of Rect)
{
	curzone := zoner;
	ptrgrab: ref Client;	# the window a press in the content area began in
	ptrbuttons := 0;	# the buttons down at the last pointer event there
	# Cursors: each window's last "cursor" request, and the one shown,
	# that of the window the pointer goes to (wm/wm's gunsight for
	# Delete, its box, its cross).  Out of the zone, the arrow.
	cursors: list of (ref Client, string);
	ptrto: ref Client;	# where the pointer went; nil out of the zone
	shown := "cursor";
	for(;;) alt {
	(c, rc) := <-join =>
		if(lucipresclient == nil && c.token == lucipretoken) {
			lucipresclient = c;
			lucipretoken = -1;
		} else if(presrenderclient == nil && c.token == presrendertoken) {
			presrenderclient = c;
			presrendertoken = -1;
		} else {
			# Otherwise an app; search ALL tasks' pending arrays
			# to find the token→id mapping, then link to the right task's slot.
			appid2 := "";
			foundtp: ref TaskPres;
			for(tpi := 0; tpi < ntaskpres; tpi++) {
				ftp := taskpres[tpi];
				if(ftp == nil)
					continue;
				<-ftp.applock;
				for(pi := 0; pi < ftp.npendingtokens; pi++) {
					if(ftp.pendingtokens[pi] == c.token) {
						appid2 = ftp.pendingids[pi];
						for(pj := pi; pj < ftp.npendingtokens - 1; pj++) {
							ftp.pendingtokens[pj] = ftp.pendingtokens[pj+1];
							ftp.pendingids[pj] = ftp.pendingids[pj+1];
						}
						ftp.npendingtokens--;
						foundtp = ftp;
						break;
					}
				}
				ftp.applock <-= 1;
				if(foundtp != nil)
					break;
			}
			if(appid2 != "" && foundtp != nil) {
				<-foundtp.applock;
				for(asi := 0; asi < foundtp.nappslots; asi++) {
					if(foundtp.appslots[asi] != nil && foundtp.appslots[asi].id == appid2) {
						if(foundtp.appslots[asi].client != nil) {
							# A later connection of an app already here
							# (a second toplevel, a dialog): one of its
							# other windows, placed in the zone and shown
							# with it (the req handler below).
							foundtp.appslots[asi].others = appendother(foundtp.appslots[asi].others, ref Other(c, 0));
							break;
						}
						foundtp.appslots[asi].client = c;
							# If this app is already the active one, hand it
							# keyboard focus now its client exists: the
							# handleprescurrent() delivery may have fired before
							# the client joined (client nil, send skipped),
							# leaving the caret dark (intermittent cursor).
							if(foundtp.activeappid == appid2)
								spawn sendctlmsg(c.ctl, "haskbdfocus 1");
						break;
					}
				}
				foundtp.applock <-= 1;
			}
		}
		rc <-= nil;
	(c, data, rc) := <-req =>
		if(rc == nil) {
			# Client disconnected — clear from lucipres slot or app slot.
			# MUST NOT fall through to the reply code below: rc is nil,
			# and alt send on a nil channel is a fatal Dis error.
			cursors = dropcursor(cursors, c);
			if(c == ptrto)
				ptrto = nil;
			shown = showcursor(cursorof(cursors, ptrto), shown);
			if(c == lucipresclient) {
				lucipresclient = nil;
				break;	# lucipres gone — presentation zone dead, exit loop
			}
			if(c == presrenderclient) {
				# presrender died; clear it so content falls back to
				# lucipres's inline draw.  Keep the loop alive.
				presrenderclient = nil;
				continue;
			}
			cleanupappslot(c);
			dropother(c, contentarea(curzone), scr);
			# App disconnected: free its windows and stop its minder in
			# wmsrv, as wm/wm does; otherwise the minder blocks forever
			# holding the client and its window images on presscr.
			c.remove();
			c.wins = nil;
			if(c.stop != nil)
				c.stop <-= 1;
			# keep preswmloop running for remaining apps
		} else {
			s := string data;
			n := len data;
			err: string;
			# !reshape / !onscreen: allocate window on first connect only.
			# Subsequent reshapes for apps are ignored (z-order managed via top/bottom).
			# !onscreen is the first !-prefixed call from wmclient (gui.b init calls
			# win.onscreen before evhandle is spawned); wmlib blocks on <-wm.images
			# after any !-prefixed write, so we must send back an image here too.
			# One of an app's later connections (see the join above)?
			oa: ref AppSlot;
			oshown := 0;
			if(c != lucipresclient && c != presrenderclient)
				(oa, oshown) = otherslot(c);
			# "cursor ..." (wmlib's request; "cursor" alone, the
			# arrow): kept for the window, shown while the pointer
			# goes to it.  Lucifer's own window changes the screen's.
			if(s == "cursor" || len s > 7 && s[0:7] == "cursor ") {
				cursors = setcursor(cursors, c, s);
				if(c == ptrto)
					shown = showcursor(s, shown);
			}
			# "kbd 1" / "kbd 0": Tk's focus moved onto a field typed
			# into, or off one (libtk's tksetkeyfocus).  On a phone the
			# keyboard on the screen follows it while the Workspace is
			# shown: a form's fields (Keyring's, Settings') could not
			# be typed into by touch.
			if(s == "kbd 1" || s == "kbd 0") {
				appkbdwant = s == "kbd 1";
				if(mobile && expanded_zone == 1)
					reqkbd(appkbdwant || activeappwantskbd());
			}
			if(len s >= 8 && s[0:8] == "!reshape" ||
			   len s >= 9 && s[0:9] == "!onscreen") {
				if(c == lucipresclient) {
					img := scr.newwindow(curzone, Draw->Refbackup, Draw->Nofill);
					if(img == nil) {
						err = "window creation failed";
						n = -1;
					} else {
						c.setimage("app", img);
						# scr.newwindow() places the new lucipres window at the TOP of
						# presscr by default, pushing any active app window behind it.
						# Re-raise the active app so it stays in front of lucipres.
						if(curtaskpres != nil) {
							ctp := curtaskpres;
							<-ctp.applock;
							for(rasi := 0; rasi < ctp.nappslots; rasi++) {
								if(ctp.appslots[rasi] != nil &&
								   ctp.appslots[rasi].id == ctp.activeappid &&
								   ctp.appslots[rasi].client != nil) {
									ctp.appslots[rasi].top();
									break;
								}
							}
							ctp.applock <-= 1;
						}
					}
				} else if(c == presrenderclient) {
					# presrender: content-area window (below the tab strip),
					# z-ordered by enforcepreszorder() like an app.
					if(c.image("app") == nil) {
						ptabh := 0;
						if(mainfont != nil) ptabh = mainfont.height + 13;
						if(touch && ptabh < MOBILE_TAPMIN) ptabh = MOBILE_TAPMIN;
						pr := Rect((curzone.min.x, curzone.min.y + ptabh), curzone.max);
						pimg := scr.newwindow(pr, Draw->Refbackup, Draw->Nofill);
						if(pimg == nil) {
							err = "window creation failed";
							n = -1;
						} else {
							pimg.draw(pimg.r, bgcol, nil, (0, 0));
							c.setimage("app", pimg);
							c.top();		# register in z-list (enables bottom())
							enforcepreszorder();	# place per current artifact
						}
					}
				} else if(menutag(s) != ".") {
					# Secondary window on an app client: a Tk menu post requests
					# its OWN window via "!reshape <tag> <reqid> <rect>" with tag
					# != ".".  Give it a real window at that rect.  Without this
					# the request fell through to the re-send branch below and
					# handed back the app's OWN image, so Tk mapped the "menu" as
					# a copy of the app at the menu's tiny rect — the app appeared
					# to jump to the top-left and clip, with no visible menu.
					mtag := menutag(s);
					mr := clamptozone(menurect(s), curzone);
					# Secondary window: give the menu its own window on the
					# presentation screen at the requested rect.
					mimg := scr.newwindow(mr, Draw->Refbackup, Draw->Nofill);
					if(mimg == nil) {
						err = "window creation failed";
						n = -1;
					} else {
						c.setimage(mtag, mimg);
						# Raise the app client so its menu window is visible
						# above lucipres (Client.top tops all its windows).
						c.top();
					}
				} else if(oa != nil) {
					# One of an app's other windows (wm/deb's Stack
					# window, a dialog): the tab is divided for it
					# (relayout).  Its height is the one it asks for
					# when it is mapped; a reshape it is told of asks
					# again for the place it was given.
					if((o := oa.other(c)) != nil && (reshapehow(s) != nil || o.h <= 0)) {
						o.h = menurect(s).dy();
						if(o.h <= 0)	# "!onscreen" names no size
							o.h = contentarea(curzone).dy() / 3;
					}
					if((err = relayout(oa, contentarea(curzone), scr, c, 0)) != nil)
						n = -1;
					else if(oshown)
						oa.top();
					else
						oa.bottom();
				} else if(c.image("app") == nil) {
					# First reshape for this app: its window in the content
					# area, above any others it made first (relayout)
					(ma, nil) := mainslot(c);
					if(ma != nil)
						err = relayout(ma, contentarea(curzone), scr, c, 0);
					else if((img := scr.newwindow(contentarea(curzone), Draw->Refbackup, Draw->Nofill)) == nil)
						err = "window creation failed";
					else {
						img.draw(img.r, bgcol, nil, (0, 0));
						c.setimage("app", img);
					}
					if(err != nil)
						n = -1;
					else {
						# Register c in the wmsrv z-list via top().
						# scr.newwindow() puts the image at z-top on the Screen,
						# but wmsrv's Client.bottom() requires c.znext != nil to
						# actually call screen.bottom().  c.top() sets c.znext so
						# a subsequent c.bottom() (in cleanupappslot/hideapp) works.
						c.top();
						# If this app belongs to a non-focused activity, hide it
						# immediately.  Without this, a background task agent's
						# app window appears over the currently-viewed activity.
						hideit := 0;
						for(otp := 0; otp < ntaskpres; otp++) {
							otp2 := taskpres[otp];
							if(otp2 == nil) continue;
							<-otp2.applock;
							for(oai := 0; oai < otp2.nappslots; oai++) {
								if(otp2.appslots[oai] != nil &&
								   otp2.appslots[oai].client == c &&
								   (otp2.actid != actid ||
									    otp2.appslots[oai].id != otp2.activeappid)) {
									hideit = 1;
									break;
								}
							}
							otp2.applock <-= 1;
							if(hideit) break;
						}
						if(hideit) {
							if(ma != nil)
								ma.bottom();
							else
								c.bottom();
						} else if(ma != nil)
							ma.top();
					}
				} else {
					# Subsequent !reshape/!onscreen: re-send the existing
					# image so wmclient's recvimage() doesn't deadlock.
					existimg := c.image("app");
					if(existimg != nil)
						c.setimage("app", existimg);
				}
			}
			# "delete <tag>": a client drops a secondary window — a Tk menu
			# being dismissed removes its window this way.  Free it (setimage
			# nil drops it from the client's window list; the Refbackup image
			# is GC'd and the screen recomposites, revealing the app beneath).
			# Guard tag != "." so a stray "delete ." can never nuke the app's
			# main window.
			if(len s >= 7 && s[0:7] == "delete " && c != lucipresclient && c != presrenderclient) {
				(dn, dtoks) := sys->tokenize(s, " ");
				if(dn >= 2 && hd tl dtoks != "." && hd tl dtoks != "app")
					c.setimage(hd tl dtoks, nil);
				else if(dn >= 2 && hd tl dtoks == "." && oa != nil) {
					# One of an app's other windows unmapped (wm/deb's
					# Stack, sent "exit"): it goes, the main window has
					# its room back, and the typing.  Mapped again, it
					# asks for a window anew.
					c.setimage("app", nil);
					if((o := oa.other(c)) != nil)
						o.h = 0;
					if(oa.kbd == c)
						slotfocus(oa, oa.client, oshown);
					relayout(oa, contentarea(curzone), scr, nil, 0);
					if(oshown)
						oa.top();
					else
						oa.bottom();
				}
			}
			# "start kbd": a window that starts taking typing gets it, as
			# under wm/wm (a dialog asking for a string must have it).
			if(s == "start kbd" && c != lucipresclient && c != presrenderclient) {
				if(oa != nil)
					slotfocus(oa, c, oshown);
				else {
					(ma, mshown) := mainslot(c);
					if(ma != nil && ma.kbd != nil)
						slotfocus(ma, c, mshown);
				}
			}
			# "embedded-exit": app signals clean exit before GC closes its wmclient fd.
			# Remove the tab immediately rather than waiting for the async fd close.
			if(s == "embedded-exit")
				cleanupappslot(c);
			# "!move"/"!size": a frame press asks to move or reshape.  The
			# zone places its windows itself, so the answer is the window
			# as it is -- but an answer: the client waits for an image
			# after any "!" request.
			if((len s >= 5 && s[0:5] == "!move" || len s >= 5 && s[0:5] == "!size") &&
			   (existimg := c.image("app")) != nil)
				c.setimage("app", existimg);
			# "embedded" (wmlib->embedded): yes, the zone frames and places
			# its windows, so the client draws no frame of its own.  The OK
			# below is the answer.
			# All other req messages ("start ptr", "start kbd", "raise", etc.) — reply OK
			alt { rc <-= (n, err) => ; * => ; }
		}
	newzoner := <-rszch =>
		curzone = newzoner;
		# handleresize() rebuilt the module-global presscr before
		# sending here.  Adopt it as our working screen: the req handler
		# below services client-initiated reshapes via scr.newwindow,
		# and the spawn-time scr param is stale once the mobile
		# accordion has rebuilt presscr (it points at the old, often
		# 1×1, collapsed screen).  Without this, lucipres and app
		# windows reallocate on a dead screen after the Workspace zone
		# is expanded post-boot.
		scr = presscr;
		# Repaint lucipres at the new zone size.  We can NOT just
		# setimage+notify: wmclient's wmreq (wmclient.b) rejects any
		# !reshape whose window name isn't "." with "invalid window
		# name", so a pushed "!reshape app ..." is silently dropped and
		# win.image never updates — the blank-white-Workspace bug after
		# a post-boot accordion expand.  Instead push a name-"." reshape
		# so lucipres re-initiates through the normal client path; the
		# req handler allocates the new window on scr and hands it back,
		# and lucipres repaints.
		if(lucipresclient != nil) {
			# Fill old image with bg before replacing to prevent ghosts.
			oldimg := lucipresclient.image("app");
			if(oldimg != nil)
				oldimg.draw(oldimg.r, bgcol, nil, (0, 0));
			lucipresclient.ctl <-= sys->sprint("!reshape . -1 %s", r2s(curzone));
		}
		# Resize ALL tasks' app windows (content area)
		tabh3 := 0;
		if(mainfont != nil) tabh3 = mainfont.height + 13;
		if(touch && tabh3 < MOBILE_TAPMIN) tabh3 = MOBILE_TAPMIN;
		appr2 := Rect((curzone.min.x, curzone.min.y + tabh3), curzone.max);
		for(rtpi := 0; rtpi < ntaskpres; rtpi++) {
			rtp := taskpres[rtpi];
			if(rtp == nil) continue;
			<-rtp.applock;
			for(asi3 := 0; asi3 < rtp.nappslots; asi3++) {
				if(rtp.appslots[asi3] != nil && rtp.appslots[asi3].client != nil) {
					# New windows for all the app's windows, on the new
					# screen.  Each is told with "!reshape ." (NOT "app"):
					# wmclient's wmreq rejects any other name, so "!reshape
					# app" was silently dropped and the app never repainted
					# its new window — leaving a fresh Refbackup window
					# showing stale backed-up screen content (e.g. the
					# previously visible app) under the active tab.  "."
					# makes the app pick up the reallocated image and redraw.
					relayout(rtp.appslots[asi3], appr2, presscr, nil, 1);
					# relayout's newwindow() tops each window on the Screen
					# z-stack.  Reallocating every app on a resize therefore
					# leaves whichever app was iterated last on top — not
					# necessarily the active one — so a stale window can
					# cover the active app (multi-app overlap after a
					# resize / activity switch).  Bottom every window except
					# the focused activity's active app; lucipres's own
					# reshape re-raises the active app above it.
					if(!(rtp.actid == actid && rtp.appslots[asi3].id == rtp.activeappid))
						rtp.appslots[asi3].bottom();
				}
			}
			rtp.applock <-= 1;
		}
		# Resize the presrender content window to match, then re-assert
		# the whole z-stack (newwindow tops each reallocated window).
		if(presrenderclient != nil) {
			oldpr := presrenderclient.image("app");
			if(oldpr != nil)
				oldpr.draw(oldpr.r, bgcol, nil, (0, 0));
			primg := presscr.newwindow(appr2, Draw->Refbackup, Draw->Nofill);
			if(primg != nil) {
				presrenderclient.setimage("app", primg);
				presrenderclient.ctl <-= sys->sprint("!reshape . -1 %s", r2s(appr2));
			}
		}
		enforcepreszorder();
	p := <-presMouseCh =>
		# Tab strip (top N px) always routes to lucipres;
		# content area routes to active app or lucipres.
		tabh_m := 0;
		if(mainfont != nil) tabh_m = mainfont.height + 13;
		if(touch && tabh_m < MOBILE_TAPMIN) tabh_m = MOBILE_TAPMIN;
		if(p.buttons < 0) {
			# mouseproc: the pointer has left the zone
			ptrto = nil;
			shown = showcursor("cursor", shown);
		} else if(p.xy.y < curzone.min.y + tabh_m) {
			# Tab strip: always deliver to lucipres
			ptrto = lucipresclient;
			shown = showcursor(cursorof(cursors, ptrto), shown);
			if(lucipresclient != nil)
				alt { lucipresclient.ptr <-= p => ; * => ; }
		} else {
			# Content area: active app or lucipres
			actclient: ref Client;
			if(curtaskpres != nil) {
				mtp := curtaskpres;
				<-mtp.applock;
				for(masi := 0; masi < mtp.nappslots; masi++) {
					if(mtp.appslots[masi] != nil && mtp.appslots[masi].id == mtp.activeappid &&
							mtp.appslots[masi].client != nil) {
						actslot := mtp.appslots[masi];
						actslot.top();	# ensure active app z-order on every pointer event
						# Which of its windows: the one a press began
						# in until every button is up, else the one
						# under the pointer.  A press there gives it
						# the typing too.
						if(ptrgrab != nil && ptrbuttons != 0)
							actclient = ptrgrab;
						else
							actclient = ptrtarget(actslot, p.xy);
						if(p.buttons != 0 && ptrbuttons == 0) {
							ptrgrab = actclient;
							slotfocus(actslot, actclient, 1);
						}
						break;
					}
				}
				mtp.applock <-= 1;
			}
			ptrbuttons = p.buttons;
			if(ptrbuttons == 0)
				ptrgrab = nil;
			if(actclient == nil) {
				# No active app: content-area input goes to presrender
				# when it's showing content (scroll/pan/PDF-nav), else to
				# lucipres (taskboard, empty).
				if(showpresrender && presrenderclient != nil)
					actclient = presrenderclient;
				else
					actclient = lucipresclient;
			}
			ptrto = actclient;
			shown = showcursor(cursorof(cursors, ptrto), shown);
			if(actclient != nil)
				alt { actclient.ptr <-= p => ; * => ; }
		}
	}
}

# A window's cursor in the zone: its last "cursor" request, else the
# arrow ("cursor" alone).
cursorof(l: list of (ref Client, string), c: ref Client): string
{
	if(c != nil)
		for(; l != nil; l = tl l)
			if((hd l).t0 == c)
				return (hd l).t1;
	return "cursor";
}

setcursor(l: list of (ref Client, string), c: ref Client, s: string): list of (ref Client, string)
{
	l = dropcursor(l, c);
	if(s != "cursor")
		l = (c, s) :: l;
	return l;
}

dropcursor(l: list of (ref Client, string), c: ref Client): list of (ref Client, string)
{
	r: list of (ref Client, string);
	for(; l != nil; l = tl l)
		if((hd l).t0 != c)
			r = hd l :: r;
	return r;
}

# The screen's cursor made want, through Lucifer's own window, if it
# is not already; the cursor now shown.
showcursor(want, shown: string): string
{
	if(want == shown)
		return shown;
	if(wmclient->win.wmctl(want) != nil)
		return shown;
	return want;
}

# --- Main loop ---

mainloop()
{
	for(;;) alt {
	p := <-cmouse =>
		if(p.buttons & M_QUIT) {
			shutdown();
			return;
		}
		if(p.buttons & M_RESIZE) {
			mainwin = win.image;
			handleresize();
		}
	<-uievent =>
		# Activity changed — reload tiles then redraw header
		loadtiles();
		drawchrome(mainwin.r);
	req := <-ctxreqch =>
		if(req == "restore")
			handlectxlayout(30, 45);
		else if(req == "expand")
			handlectxlayout(20, 30);
	newact := <-switchch =>
		switchactivity(newact);
	}
}

# Switch channel — globallistener sends new activity id
switchch: chan of int;

switchactivity(newid: int)
{
	if(newid == actid)
		return;

	actid = newid;
	# Tell luciuisrv which activity is focused so tools (e.g. launch)
	# that read /mnt/ui/activity/current get the correct id.
	writefile(sys->sprint("%s/activity/current", mountpt), string newid);
	loadlabel();
	loadstatus();

	# Clear urgency on the newly focused activity
	writefile(sys->sprint("%s/activity/%d/urgency", mountpt, newid), "0");
	updatetile(newid, "urgency", "0");

	# Point at the new task, set its active app from its persisted
	# /presentation/current, then let enforcepreszorder() re-assert the
	# whole shared-presscr z-stack (bottom every other activity's apps,
	# lucipres above them, the new active app on top).  Doing the bulk
	# bottom/top by hand here used to leave windows from the previous
	# activity floating over the new one on the shared screen.
	newtp := lookuptaskpres(newid);
	curtaskpres = newtp;
	if(newtp != nil) {
		curid := "";
		s := readfile(sys->sprint("%s/activity/%d/presentation/current", mountpt, newid));
		if(s != nil) {
			curid = strip(s);
			at := readfile(sys->sprint("%s/activity/%d/presentation/%s/type",
				mountpt, newid, curid));
			if(at != nil) at = strip(at);
			if(at != "app")
				curid = "";
		}
		<-newtp.applock;
		newtp.activeappid = curid;
		newtp.applock <-= 1;
	}
	enforcepreszorder();

	# Kill and respawn nslistener so it reads events for the new activity.
	# nslistener blocks on sys->read() of the per-activity event file;
	# killing it is the only way to redirect it to the new activity.
	# Killed holding applock or tilelock, it left the zone waiting for
	# them for good.
	<-nslock;
	if(nslistenerpid >= 0) {
		fd := sys->open("/prog/" + string nslistenerpid + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
	}
	nslock <-= 1;
	startnslistener();

	# Signal zone modules to switch to new activity
	ev := "switchactivity " + string newid;
	convEvCh <-= ev;
	ctxEvCh <-= ev;
	if(lucipres_g != nil)
		lucipres_g->deliverevent(ev);
		if(presrender_g != nil)
			presrender_g->deliverevent(ev);

	# Reload tiles and redraw header
	loadtiles();
	drawchrome(mainwin.r);
}

handlectxlayout(cp, pp: int)
{
	conv_pct = cp;
	pres_pct = pp;
	handleresize();
}

# Allocate (or reallocate) the three title-bar sub-images on mainscr at
# the rects implied by mobile_*_title_y (set by zonerects). Must be
# called AFTER zonerects has run for the current state and BEFORE
# drawchrome paints into them. Returns 1 on success, 0 on failure.
alloctitleimgs(): int
{
	if(!mobile || mainscr == nil) {
		sys->fprint(sys->fildes(2),
			"lucifer/accordion: alloctitleimgs skipped (mobile=%d mainscr nil=%d)\n",
			mobile, mainscr == nil);
		return 0;
	}
	titleh := MOBILE_TITLEBARH;
	cr := Rect((mainwin.r.min.x, mobile_ctx_title_y),
		   (mainwin.r.max.x, mobile_ctx_title_y + titleh));
	pr := Rect((mainwin.r.min.x, mobile_pres_title_y),
		   (mainwin.r.max.x, mobile_pres_title_y + titleh));
	cnvr := Rect((mainwin.r.min.x, mobile_conv_title_y),
		     (mainwin.r.max.x, mobile_conv_title_y + titleh));
	sys->fprint(sys->fildes(2),
		"lucifer/accordion: alloctitleimgs ctx=(%d,%d)-(%d,%d) pres=(%d,%d)-(%d,%d) conv=(%d,%d)-(%d,%d)\n",
		cr.min.x, cr.min.y, cr.max.x, cr.max.y,
		pr.min.x, pr.min.y, pr.max.x, pr.max.y,
		cnvr.min.x, cnvr.min.y, cnvr.max.x, cnvr.max.y);
	titlectx_img  = mainscr.newwindow(cr,   Draw->Refbackup, Draw->Nofill);
	titlepres_img = mainscr.newwindow(pr,   Draw->Refbackup, Draw->Nofill);
	titleconv_img = mainscr.newwindow(cnvr, Draw->Refbackup, Draw->Nofill);
	if(titlectx_img == nil || titlepres_img == nil || titleconv_img == nil) {
		sys->fprint(sys->fildes(2),
			"lucifer/accordion: alloctitleimgs FAILED (ctx nil=%d pres nil=%d conv nil=%d)\n",
			titlectx_img == nil, titlepres_img == nil, titleconv_img == nil);
		return 0;
	}
	sys->fprint(sys->fildes(2),
		"lucifer/accordion: alloctitleimgs allocated all three title images\n");
	return 1;
}

# topexpandedzone: arrange mainscr's z-order so the expanded zone is
# visible and the three title bars sit on top. Final bottom→top stack:
# pressubimg (invariant, with presscr's child app windows on it), the
# inactive zone images, the expanded zone, then the three title images.
topexpandedzone()
{
	if(!mobile)
		return;
	case expanded_zone {
	0 => if(convimg != nil) convimg.top();
	1 => if(pressubimg != nil) pressubimg.top();
	2 => if(ctximg != nil) ctximg.top();
	}
	# Titles on top, always. Their rects don't overlap each other so
	# the order among them doesn't matter — only that they're above
	# the zone images.
	if(titlectx_img  != nil) titlectx_img.top();
	if(titlepres_img != nil) titlepres_img.top();
	if(titleconv_img != nil) titleconv_img.top();
	sys->fprint(sys->fildes(2),
		"lucifer/accordion: topexpandedzone expanded=%d (titles raised: ctx=%d pres=%d conv=%d)\n",
		expanded_zone,
		titlectx_img != nil, titlepres_img != nil, titleconv_img != nil);
}

handleresize()
{
	r := mainwin.r;
	chooselayout(r);
	h := dockh;
	if(h > r.dy() * 6 / 10)
		h = r.dy() * 6 / 10;
	if(h > 0)
		r.max.y -= h;

	# Mobile accordion toggle: mainwin geometry unchanged, only which
	# zone is expanded. pressubimg's rect is invariant (presmaxr in
	# zonerects) so we do NOT touch it — that's what preserves child
	# app windows on presscr (INFR-137). convimg / ctximg and the
	# three title-bar sub-images DO get reallocated to match the new
	# title positions; none of them host child windows so reallocation
	# is safe.
	if(mobile && r.eq(lastlaidout) && mainscr != nil && pressubimg != nil) {
		sys->fprint(sys->fildes(2),
			"lucifer/accordion: handleresize CHEAP path expanded=%d\n",
			expanded_zone);
		(convr_t, _, ctxr_t) := zonerects(r);
		newconv := mainscr.newwindow(convr_t, Draw->Refbackup, Draw->Nofill);
		newctx  := mainscr.newwindow(ctxr_t,  Draw->Refbackup, Draw->Nofill);
		if(newconv == nil || newctx == nil) {
			sys->fprint(sys->fildes(2),
				"lucifer/accordion: cheap path newwindow FAILED (conv nil=%d ctx nil=%d)\n",
				newconv == nil, newctx == nil);
			return;
		}
		convimg = newconv;
		ctximg  = newctx;
		if(!alloctitleimgs())
			return;
		topexpandedzone();
		drawchrome(r);
		# Hand the freshly-sized sub-images to the zone modules so
		# they redraw at the new rect. Blocking sends — see the
		# full-path comment below; channels buffer upstream in wm
		# so quick consecutive toggles aren't lost.
		convRszCh <-= convimg;
		ctxRszCh  <-= ctximg;
		return;
	}

	(convr, presr, ctxr) := zonerects(r);
	preszone = presr;

	# Release the "lucifer-pres" name from the previous pressubimg
	# BEFORE allocating a new one. Otherwise the server-side name
	# table still has the name claimed against the old image's id
	# when we try to claim it for the new image — flushimage fails
	# with "image name in use" and the resize half-applies. (Child
	# windows on the old presscr keep the old pressubimg alive past
	# our local reassignment below; explicit name release is the
	# only safe path.)
	if(pressubimg != nil)
		pressubimg.name("lucifer-pres", 0);

	# Recreate all zone sub-images on a fresh mainscr.
	# Must happen before drawchrome so separators are drawn on top of the fill.
	#
	# The zones are laid out again on the screen they had, not a fresh
	# one (first seen on a phone; the desktop's columns had it as soon
	# as a tablet docked the keyboard on the screen under them).  The
	# old windows (the presentation zone's, held by its apps until
	# preswmloop moves them) are freed after the new ones are drawn; freed from a screen of their own, each painted
	# its rectangle in that screen's fill over the new zones -- the
	# Chat title and the chat gone blank each time the keyboard on the
	# screen showed or hid.  On one screen, a window freed shows what
	# is beneath it, and the new windows are above.  A screen turned (a
	# phone's or tablet's rotation, an iPad's Split View) replaces the
	# window itself, and the old screen is clipped to the old window's
	# size: the zones go on a screen of the new one.
	if(mainscr == nil || mainscr.image != mainwin)
		mainscr = Screen.allocate(mainwin, bgcol, 0);
	if(mainscr == nil)
		return;
	convimg = mainscr.newwindow(convr, Draw->Refbackup, Draw->Nofill);
	ctximg  = mainscr.newwindow(ctxr,  Draw->Refbackup, Draw->Nofill);
	pressubimg = mainscr.newwindow(presr, Draw->Refbackup, Draw->Nofill);
	dockscr = nil;
	if(h > 0){
		dockr = Rect((mainwin.r.min.x, r.max.y), mainwin.r.max);
		dockimg := mainscr.newwindow(dockr, Draw->Refbackup, Draw->Nofill);
		if(dockimg != nil){
			dockimg.draw(dockr, bgcol, nil, (0, 0));
			dockscr = Screen.allocate(dockimg, bgcol, 0);
		}
		# the keyboard asks again for its window, now there is a strip
		if(dockclient != nil && dockscr != nil)
			spawn sendctlmsg(dockclient.ctl, sys->sprint("!reshape . -1 %s", r2s(dockr)));
	}
	if(convimg == nil || ctximg == nil || pressubimg == nil) {
		sys->fprint(sys->fildes(2), "lucifer: handleresize: newwindow failed (mobile=%d expanded=%d) convr=%s presr=%s ctxr=%s\n",
			mobile, expanded_zone, r2s(convr), r2s(presr), r2s(ctxr));
		return;
	}
	# Made in a local and then put in presscr, which preswmloop reads: a
	# builtin's result goes straight into the variable assigned, which
	# is nil until the screen is made, and making it lets the VM go.
	# preswmloop, still on the resize before this one, read it then and
	# ended ("nil Screen"), and Lucifer with it.
	newscr := Screen.allocate(pressubimg, bgcol, 0);
	if(newscr == nil)
		return;
	presscr = newscr;
	pressubimg.name("lucifer-pres", 1);

	# presscr was just reallocated — refresh lucipres's handle so its
	# context-menu overlays land on the live screen, not the stale one.
	if(lucipres_g != nil)
		lucipres_g->setpresscr(presscr);

	# Mobile accordion: allocate the title-bar sub-images on the fresh
	# mainscr so drawchrome can paint into them. Desktop path leaves
	# these nil — drawchrome's mobile branch is the only consumer.
	sys->fprint(sys->fildes(2),
		"lucifer/accordion: handleresize FULL path expanded=%d\n",
		expanded_zone);
	if(mobile && !alloctitleimgs())
		return;

	# Redraw chrome after zone allocation so separators are visible
	drawchrome(r);

	# Send new images to conv and ctx zones.
	#
	# These were previously `alt { ... <-= ... => ; * => ; }` —
	# non-blocking with default-drop. On a chan[1], the second
	# rapid tap silently dropped the new image because the receiver
	# was still consuming the first one. Symptom: tap Workspace,
	# then quickly tap back to Chat — the chat body stays empty
	# because LuciConv never got the new image and its for-select
	# loop never re-entered the redraw path. (See INFR-121 bug #1
	# "display does not always refresh".)
	#
	# Blocking is safe: the zone goroutines are always spawned
	# before any handleresize fires (see init()), and their
	# select loops are non-blocking on the receive side. Worst case
	# we wait for a busy redraw to drain, which is the right
	# behaviour — better visible latency than silent drop.
	convRszCh <-= convimg;
	ctxRszCh  <-= ctximg;

	# For pres zone: update presscr global first (preswmloop reads it),
	# then send new rect; channel ordering ensures preswmloop sees new presscr.
	presRszCh <-= presr;

	# All three mobile zones now overlap on the full body rect; raise the
	# expanded one to the front.  Record the geometry so a subsequent zone
	# toggle takes the cheap re-z-order path above.
	topexpandedzone();
	lastlaidout = r;
}

shutdown()
{
	fd := sys->open("/dev/sysctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "halt");
	wmclient->win.wmctl("exit");
}

# --- Namespace reading (header only) ---

loadlabel()
{
	s := readfile(sys->sprint("%s/activity/%d/label", mountpt, actid));
	if(s != nil)
		actlabel = strip(s);
	else
		actlabel = "";
}

loadstatus()
{
	s := readfile(sys->sprint("%s/activity/%d/status", mountpt, actid));
	if(s != nil)
		actstatus = strip(s);
	else
		actstatus = "";
}

# Read all activities from /mnt/ui/ and populate tile state
loadtiles()
{
	# Read before taking the lock: the read touches no tile state, and a
	# failed one returned holding it, so the blinker, updatetile and the
	# pointer's tile code all waited on it for good.
	info := readfile(mountpt + "/ctl");
	if(info == nil)
		return;
	<-tilelock;
	info = strip(info);

	# Parse "activities: id1 id2 ..." line
	ids: list of int;
	nids := 0;
	lines := splitlines(info);
	for(; lines != nil; lines = tl lines) {
		line := hd lines;
		if(hasprefix(line, "activities:")) {
			rest := strip(line[len "activities:":]);
			if(rest != "") {
				words := splitwords(rest);
				for(; words != nil; words = tl words) {
					id := strtoint(hd words);
					if(id >= 0) {
						ids = id :: ids;
						nids++;
					}
				}
			}
		}
	}

	# Reverse to preserve order
	rids: list of int;
	for(; ids != nil; ids = tl ids)
		rids = hd ids :: rids;
	ids = rids;

	# Allocate tiles array
	if(tiles == nil || len tiles < nids)
		tiles = array[nids + 4] of ref TileInfo;
	ntiles = 0;

	for(; ids != nil; ids = tl ids) {
		id := hd ids;
		label := readfile(sys->sprint("%s/activity/%d/label", mountpt, id));
		status := readfile(sys->sprint("%s/activity/%d/status", mountpt, id));
		urgstr := readfile(sys->sprint("%s/activity/%d/urgency", mountpt, id));
		if(label != nil)
			label = strip(label);
		if(status != nil)
			status = strip(status);
		else
			status = "";
		if(status == "hidden")
			continue;
		urg := 0;
		if(urgstr != nil)
			urg = strtoint(strip(urgstr));
		if(ntiles >= len tiles) {
			na := array[len tiles * 2] of ref TileInfo;
			na[0:] = tiles[0:ntiles];
			tiles = na;
		}
		tiles[ntiles++] = ref TileInfo(id, label, status, urg, 0, 0);
		if(urg > 0)
			wakeblinker();
	}
	tilelock <-= 1;
}

wakeblinker()
{
	alt { blinkwake <-= 1 => ; * => ; }
}

# Update a single tile field without full reload
updatetile(id: int, field, val: string)
{
	<-tilelock;
	for(i := 0; i < ntiles; i++) {
		if(tiles[i].id == id) {
			if(field == "status")
				tiles[i].status = val;
			else if(field == "label")
				tiles[i].label = val;
			else if(field == "urgency") {
				tiles[i].urgency = strtoint(val);
				if(tiles[i].urgency > 0)
					wakeblinker();
			}
			tilelock <-= 1;
			return;
		}
	}
	tilelock <-= 1;
}

# Split string into lines on \n
splitlines(s: string): list of string
{
	result: list of string;
	start := 0;
	for(i := 0; i < len s; i++) {
		if(s[i] == '\n') {
			if(i > start)
				result = s[start:i] :: result;
			start = i + 1;
		}
	}
	if(start < len s)
		result = s[start:] :: result;
	# reverse
	rev: list of string;
	for(; result != nil; result = tl result)
		rev = hd result :: rev;
	return rev;
}

# Split string into whitespace-separated words
splitwords(s: string): list of string
{
	result: list of string;
	i := 0;
	for(;;) {
		# skip whitespace
		while(i < len s && (s[i] == ' ' || s[i] == '\t'))
			i++;
		if(i >= len s)
			break;
		start := i;
		while(i < len s && s[i] != ' ' && s[i] != '\t')
			i++;
		result = s[start:i] :: result;
	}
	# reverse
	rev: list of string;
	for(; result != nil; result = tl result)
		rev = hd result :: rev;
	return rev;
}

# Listen for global events (activity new/delete/switch/urgency)
globallistener()
{
	# INFR-28: open the event stream ONCE and reuse the fid across
	# many reads, seeking back to 0 after each read so the styx
	# client-side offset doesn't accumulate (same fix the wm apps'
	# themelistener uses).  The previous open-read-close-per-event
	# pattern caused events published BETWEEN close and reopen to
	# be lost — luciuisrv removes the EventSub on Clunk, so during
	# the gap no buffered subscription exists for lucifer.  Result:
	# lucifer chrome (top bar, activity tile) and the zones it routes
	# to via channels (chat / context / presentation) silently missed
	# many theme switches even though wm apps with persistent fds
	# always saw them.
	evpath := mountpt + "/event";
	fd: ref Sys->FD;
	backoff := 500;
	for(;;) {
		if(fd == nil) {
			fd = sys->open(evpath, Sys->OREAD);
			if(fd == nil) {
				sys->sleep(backoff);
				if(backoff < 8000)
					backoff *= 2;
				continue;
			}
		}
		buf := array[4096] of byte;
		n := sys->read(fd, buf, len buf);
		if(n <= 0) {
			# Spurious EOF — drop the fid and re-open after backoff.
			fd = nil;
			sys->sleep(backoff);
			if(backoff < 8000)
				backoff *= 2;
			continue;
		}
		backoff = 500;
		ev := strip(string buf[0:n]);
		# Reset client-side offset for the next read on this fid.
		sys->seek(fd, big 0, Sys->SEEKSTART);
		if(hasprefix(ev, "newtask ")) {
			# Direct task creation from lucipres "+" button.
			# Provision with full budget (no tools= → default) and
			# inherit bound paths so the new task has the same access.
			newid := strtoint(strip(ev[len "newtask ":]));
			if(newid > 0) {
				# Remove stale per-task state from previous sessions so
				# lucibridge doesn't inject an old agenda: activity ids reset
				# each session and are reused, and these files persist under
				# /tmp/veltro/tasks/. (The earlier paths omitted the tasks/
				# component, so the stale brief survived and a fresh Task+
				# activity auto-started the previous task — the pony-brief leak.)
				sys->remove("/tmp/veltro/tasks/brief." + string newid);
				sys->remove("/tmp/veltro/tasks/instructions." + string newid);
				sys->remove("/tmp/veltro/tasks/model." + string newid);
				sys->remove("/tmp/veltro/tasks/agenttype." + string newid);
				provision := "provision " + string newid;
				# Pass user-bound paths
				paths := readfile("/tool/paths");
				if(paths != nil && paths != "") {
					pcsv := "";
					(nil, ptoks) := sys->tokenize(strip(paths), "\n");
					for(; ptoks != nil; ptoks = tl ptoks) {
						p := provisionpatharg(hd ptoks);
						if(p == "") continue;
						if(pcsv != "")
							pcsv += ",";
						pcsv += p;
					}
					if(pcsv != "")
						provision += " paths=" + pcsv;
				}
				writefile("/mnt/toolctl/ctl", provision);
				# Create per-task wmsrv and relay its events to the main preswmloop
				newtp := newtaskpres(newid);
				if(newtp == nil)
					sys->fprint(stderr, "lucifer: failed to create task pres for %d\n", newid);
				else {
					spawn joinrelay(newtp, mainjoin);
					spawn reqrelay(newtp, mainreq);
				}
				# Switch to new activity
				alt { switchch <-= newid => ; * => ; }
			}
			# Also update tiles/taskboard
			if(lucipres_g != nil)
				lucipres_g->deliverevent("activity new " + string newid);
			alt { uievent <-= 1 => ; * => ; }
		}
		if(hasprefix(ev, "applaunch ")) {
			# "applaunch <activityid> <artifactid>"
			# Launch the app in the EXACT activity that created it,
			# regardless of which activity the user is viewing.
			rest := strip(ev[len "applaunch ":]);
			(nil, toks) := sys->tokenize(rest, " \t");
			if(toks != nil && tl toks != nil) {
				targetact := strtoint(hd toks);
				appid := hd tl toks;
				if(targetact >= 0 && appid != "")
					checklaunchapp(appid, targetact);
			}
		}
		if(hasprefix(ev, "activity ")) {
			# Check if this is a switch event (format: "activity {id}")
			rest := strip(ev[len "activity ":]);
			if(hasprefix(rest, "delete ")) {
				# If the deleted activity is the current one, switch to activity 0
				delrest := strip(rest[len "delete ":]);
				delid := strtoint(delrest);
				if(delid >= 0 && delid == actid)
					alt { switchch <-= 0 => ; * => ; }
				if(delid > 0)
					spawn teardowntask(delid);
			} else if(!hasprefix(rest, "new ") && !hasprefix(rest, "urgency ")) {
				# Pure switch event: "activity {id}"
				newid := strtoint(rest);
				if(newid >= 0 && newid != actid)
					alt { switchch <-= newid => ; * => ; }
			}
			# Notify lucipres so taskboard redraws with updated activities
			if(lucipres_g != nil)
				lucipres_g->deliverevent(ev);
		if(presrender_g != nil)
			presrender_g->deliverevent(ev);
			# Any activity event: signal main loop to reload tiles and redraw
			alt { uievent <-= 1 => ; * => ; }
		}
	}
}


# Live theme switch, whoever wrote /lib/lucifer/theme/current
# (lucitheme->watch): reload colours, redraw chrome, notify zones
themewatcher()
{
	lt := load Lucitheme Lucitheme->PATH;
	if(lt == nil)
		return;
	lt->serve();	# a session's root; done already under a profile
	c := lt->watch();
	for(;;)
		themechanged("theme " + <-c);
}

themechanged(ev: string)
{
	reloadtheme();
	convEvCh <-= ev;
	ctxEvCh <-= ev;
	if(lucipres_g != nil)
		lucipres_g->deliverevent(ev);
	if(presrender_g != nil)
		presrender_g->deliverevent(ev);
	# Push "retheme" down every embedded app's ctl channel.  The
	# stock tkclient loop routes it (<-top.ctxt.ctl => wmctl) to the
	# libtk "retheme" command, so ANY Tk app — including ones with no
	# theme listener of their own (tetris, task, …) and .dis-only apps
	# (they load the current tkclient at runtime) — refreshes its
	# colour environment.  Apps that also self-handle theme events are
	# unaffected (retheme is idempotent).
	for(tti := 0; tti < ntaskpres; tti++) {
		ttp := taskpres[tti];
		if(ttp == nil)
			continue;
		<-ttp.applock;
		for(tai := 0; tai < ttp.nappslots; tai++) {
			if(ttp.appslots[tai] == nil || ttp.appslots[tai].client == nil)
				continue;
			alt { ttp.appslots[tai].client.ctl <-= "retheme" => ; * => ; }
			# Spawned: an app's windows often share one loop (wm/deb's
			# do), which is not back at its alt for the next one yet.
			for(ol := ttp.appslots[tai].others; ol != nil; ol = tl ol)
				spawn sendctlmsg((hd ol).c.ctl, "retheme");
			if((dv := ttp.appslots[tai].div) != nil)
				dv.draw(dv.r, bordercol, nil, (0, 0));
		}
		ttp.applock <-= 1;
	}
	alt { uievent <-= 1 => ; * => ; }
}

# Toggle blink state for urgency tiles; with none urgent, wait for one
# rather than waking twice a second to find none
tileblinker()
{
	for(;;) {
		sys->sleep(500);
		# Check if any tile has urgency > 0
		<-tilelock;
		hasurgency := 0;
		for(i := 0; i < ntiles; i++) {
			if(tiles[i].urgency > 0) {
				hasurgency = 1;
				break;
			}
		}
		if(hasurgency)
			blinkon = 1 - blinkon;
		else
			blinkon = 0;
		tilelock <-= 1;
		if(hasurgency)
			alt { uievent <-= 1 => ; * => ; }
		else
			<-blinkwake;
	}
}

startnslistener()
{
	pidc := chan of int;
	spawn nslistener(pidc);
	nslistenerpid = <-pidc;
}

nslistener(pidc: chan of int)
{
	# INFR-28: same long-lived fid + seek-to-0 pattern as
	# globallistener.  Per-activity events also get lost when
	# the open-close-reopen gap straddles a publish.
	evpath := sys->sprint("%s/activity/%d/event", mountpt, actid);
	pidc <-= sys->pctl(0, nil);
	fd: ref Sys->FD;
	backoff := 500;
	for(;;) {
		if(fd == nil) {
			fd = sys->open(evpath, Sys->OREAD);
			if(fd == nil) {
				sys->sleep(backoff);
				if(backoff < 8000)
					backoff *= 2;
				continue;
			}
		}
		buf := array[4096] of byte;
		n := sys->read(fd, buf, len buf);
		if(n <= 0) {
			fd = nil;
			sys->sleep(backoff);
			if(backoff < 8000)
				backoff *= 2;
			continue;
		}
		backoff = 500;	# reset on successful read
		ev := strip(string buf[0:n]);
		sys->seek(fd, big 0, Sys->SEEKSTART);
		if(hasprefix(ev, "conversation ")) {
			convEvCh <-= ev;
			continue;
		}
		if(ev == "catalog" || hasprefix(ev, "context ")) {
			ctxEvCh <-= ev;
			continue;
		}
		<-nslock;
		if(ev == "status") {
			loadstatus();
			updatetile(actid, "status", actstatus);
			alt { uievent <-= 1 => ; * => ; }
		} else if(ev == "label") {
			loadlabel();
			updatetile(actid, "label", actlabel);
			alt { uievent <-= 1 => ; * => ; }
		} else if(ev == "urgency") {
			s := readfile(sys->sprint("%s/activity/%d/urgency", mountpt, actid));
			if(s != nil)
				updatetile(actid, "urgency", strip(s));
			alt { uievent <-= 1 => ; * => ; }
		} else if(hasprefix(ev, "presentation ")) {
			# Always deliver to lucipres for tab/artifact updates
			if(lucipres_g != nil)
				lucipres_g->deliverevent(ev);
			if(presrender_g != nil)
				presrender_g->deliverevent(ev);
			# App launches are handled by globallistener via "applaunch"
			# events — never via nslistener — so apps always target the
			# correct activity regardless of which activity is focused.
			if(hasprefix(ev, "presentation kill ")) {
				killid := strip(ev[len "presentation kill ":]);
				if(killid != "")
					killapp(killid);
			} else if(hasprefix(ev, "presentation close ")) {
				askapp(strip(ev[len "presentation close ":]));
			} else if(ev == "presentation current") {
				handleprescurrent();
			}
		}
		nslock <-= 1;
	}
}

# --- Event handling ---

eventproc()
{
	wmsize := startwmsize();
	for(;;) alt {
	wmsz := <-wmsize =>
		# Only resize if the window size actually changed (ignore move-only events)
		if(wmsz.max.x == mainwin.r.dx() && wmsz.max.y == mainwin.r.dy())
			break;
		win.image = win.screen.newwindow(wmsz, Draw->Refnone, Draw->Nofill);
		p := ref zpointer;
		mainwin = win.image;
		p.buttons = M_RESIZE;
		cmouse <-= p;
	e := <-win.ctl or
	e = <-win.ctxt.ctl =>
		p := ref zpointer;
		if(e == "exit") {
			p.buttons = M_QUIT;
			cmouse <-= p;
		} else {
			wmclient->win.wmctl(e);
			if(win.image != mainwin) {
				mainwin = win.image;
				p.buttons = M_RESIZE;
				cmouse <-= p;
			}
		}
	}
}

mouseproc()
{
	# Mobile touch (button-1) tile-strip gesture state: a press becomes a
	# horizontal drag-scroll if it moves, or an activity switch on release
	# if it does not — so a swipe never switches the activity under the
	# finger.  Desktop keeps switch-on-press.
	tiledragging := 0;
	tiledragstartx := 0;
	tiledragstartoff := 0;
	tilependid := -1;	# activity id to switch to on release (mobile tap)
	tilepressed := 0;	# a button-1 press is active in the tile strip
	SLOP: con 20;
	prevb := 0;
	inpres := 0;	# the last event went to the presentation zone
	for(;;) {
		p := <-win.ctxt.ptr;
		# the microphone let go: what was said while it was held is sent
		# (a finger held still becomes button 3 after half a second:
		# the key is down until every button is up, and nothing else
		# sees that press)
		if(micpressed) {
			prevb = p.buttons;
			if(p.buttons == 0) {
				micpressed = 0;
				micup(p.msec);
			}
			continue;
		}
		# Leaving the zone, buttons up: its cursor goes (preswmloop
		# shows the cursor of the app the pointer is in).  A press
		# begun there keeps it until let go, as a window's grab does.
		if(inpres && p.buttons == 0 &&
		   (!p.xy.in(preszone) || mobile && expanded_zone != 1 ||
		    dockclient != nil && dockscr != nil && p.xy.in(dockr))) {
			alt {
			presMouseCh <-= ref Pointer(-1, p.xy, p.msec) =>
				inpres = 0;
			* =>
				;	# full: told with the next event
			}
		}
		# the keyboard on the screen's: a press in its strip and the
		# rest of that press.  Not taken as where the mouse is, which
		# decides (on a desktop) which zone has the keyboard.
		if(dockclient != nil && (dockgrab || dockscr != nil && p.xy.in(dockr))){
			dockgrab = p.buttons != 0;
			alt { dockclient.ptr <-= p => ; * => ; }
			continue;
		}
		lastmousex = p.xy.x;
		if(wmclient->win.pointer(*p) == 0) {
			wasdown := prevb;
			prevb = p.buttons;
			headerh := headerheight();
			titleh  := 0;
			if(mobile)
				titleh  = MOBILE_TITLEBARH;
			# KLUDGE-MOBILE-ACCORDION-INFR-119 — title-bar tap →
			# switch expanded zone. Check this before falling through
			# to header / zone routing so a tap in a title bar can't
			# accidentally fire other handlers.
			if(mobile && (p.buttons & 1)) {
				y := p.xy.y;
				if(y >= mobile_conv_title_y && y < mobile_conv_title_y + titleh) {
					setexpandedzone(0);
					continue;
				}
				if(y >= mobile_pres_title_y && y < mobile_pres_title_y + titleh) {
					setexpandedzone(1);
					continue;
				}
				if(y >= mobile_ctx_title_y && y < mobile_ctx_title_y + titleh) {
					setexpandedzone(2);
					continue;
				}
			}
			# The logo: a press on it opens Settings in the workspace
			# (on a phone there is no other way to it that needs no agent)
			if(touch && (p.buttons & 1) && (wasdown & 1) == 0 &&
			   p.xy.y < mainwin.r.min.y + headerh && p.xy.x < logox1) {
				opensettings();
				continue;
			}
			# The microphone: a press on it switches talk
			if(micx0 >= 0 && (p.buttons & 1) && (wasdown & 1) == 0 &&
			   p.xy.y < mainwin.r.min.y + headerh && p.xy.x >= micx0) {
				micpressed = 1;
				micdown(1, p.msec);
				continue;
			}
			# Touch: tile-strip (activity bar) touch gesture.  A press
			# in the header arms; a horizontal drag scrolls the strip; a
			# release without a drag switches the activity.  This defers
			# the switch off button-1 down so a swipe never activates the
			# tile under the finger.  Desktop keeps switch-on-press below.
			if(touch) {
				inheader := p.xy.y < mainwin.r.min.y + headerh;
				if((p.buttons & 1) && (wasdown & 1) == 0 && inheader) {
					cid := -1;
					<-tilelock;
					for(i := 0; i < ntiles; i++) {
						t := tiles[i];
						if(p.xy.x >= t.x && p.xy.x < t.x + t.w) {
							if(t.id != actid)
								cid = t.id;
							break;
						}
					}
					tilelock <-= 1;
					tilependid = cid;
					tiledragstartx = p.xy.x;
					tiledragstartoff = tilescrollx;
					tiledragging = 0;
					tilepressed = 1;
					continue;
				}
				if(tilepressed && (p.buttons & 1)) {
					ddx := tiledragstartx - p.xy.x;
					addx := ddx;
					if(addx < 0) addx = -addx;
					if(addx > SLOP)
						tiledragging = 1;
					if(tiledragging) {
						noff := tiledragstartoff + ddx;
						if(noff < 0) noff = 0;
						if(noff > tiletotalw) noff = tiletotalw;
						if(noff != tilescrollx) {
							tilescrollx = noff;
							alt { uievent <-= 1 => ; * => ; }
						}
					}
					continue;
				}
				if(tilepressed && (p.buttons & 1) == 0) {
					if(!tiledragging && tilependid >= 0)
						writefile(mountpt + "/activity/current", string tilependid);
					tilepressed = 0;
					tiledragging = 0;
					tilependid = -1;
					continue;
				}
			}
			# Header area: tile clicks and scroll
			if(p.xy.y < mainwin.r.min.y + headerh) {
				if(p.buttons & 1) {
					# Button-1: click on tile to switch activity
					clickid := -1;
					<-tilelock;
					for(i := 0; i < ntiles; i++) {
						t := tiles[i];
						if(p.xy.x >= t.x && p.xy.x < t.x + t.w) {
							if(t.id != actid)
								clickid = t.id;
							break;
						}
					}
					tilelock <-= 1;
					if(clickid >= 0)
						writefile(mountpt + "/activity/current", string clickid);
				} else if(p.buttons & 4) {
					# Button-3: right-click context menu on tile
					menutileid := -1;
					<-tilelock;
					for(i := 0; i < ntiles; i++) {
						t := tiles[i];
						if(p.xy.x >= t.x && p.xy.x < t.x + t.w) {
							if(t.id != 0)
								menutileid = t.id;
							break;
						}
					}
					tilelock <-= 1;
					if(menutileid >= 0 && menumod != nil) {
						mitems := array[] of {"End Task"};
						mpop := menumod->new(mitems);
						mres := mpop.show(mainwin, p.xy, win.ctxt.ptr);
						if(mres == 0)
							writefile(mountpt + "/ctl", "activity delete " + string menutileid);
						alt { uievent <-= 1 => ; * => ; }
					}
				} else if(p.buttons & 8) {
					# Scroll up (left)
					tilescrollx -= 40;
					if(tilescrollx < 0)
						tilescrollx = 0;
					alt { uievent <-= 1 => ; * => ; }
				} else if(p.buttons & 16) {
					# Scroll down (right)
					tilescrollx += 40;
					if(tilescrollx > tiletotalw)
						tilescrollx = tiletotalw;
					alt { uievent <-= 1 => ; * => ; }
				}
				continue;
			}
			if(mobile) {
				# KLUDGE-MOBILE-ACCORDION-INFR-119 — only the expanded
				# zone gets pointer events; the collapsed ones have
				# zero body height anyway.
				case expanded_zone {
				1 => alt { presMouseCh <-= p => inpres = 1; * => ; }
				2 => alt { ctxMouseCh  <-= p => ; * => ; }
				*  => alt { convMouseCh <-= p => ; * => ; }
				}
			} else {
				# Desktop: route by X position to zones
				if(pres_zone_minx > 0 && p.xy.x >= pres_zone_minx &&
						p.xy.x < pres_zone_maxx) {
					# Presentation zone
					alt { presMouseCh <-= p => inpres = 1; * => ; }
				} else if(ctx_zone_minx > 0 && p.xy.x >= ctx_zone_minx) {
					# Context zone
					alt { ctxMouseCh <-= p => ; * => ; }
				} else {
					# Conversation zone (default)
					alt { convMouseCh <-= p => ; * => ; }
				}
			}
		}
	}
}

kbdproc()
{
	# ANSI escape sequence decoder state
	escstate := 0;	# 0=normal, 1=saw-ESC, 2=saw-ESC[, 3=collecting-arg
	escarg   := 0;

	for(;;) {
		c := <-win.ctxt.kbd;

		# Ctrl+Space, anywhere: the microphone (togglemic)
		if(c == 0 && escstate == 0) {
			micdown(0, 0);
			continue;
		}

		# Decode ANSI escape sequences (a serial console's) to
		# keyboard.h's keys, as the emulator and the native kernel send
		# them, so every app sees one set; those keys pass through.
		# (It made X11 keysyms, 16rFF52 for Up, which no app took.)
		if(c < Keyboard->Spec || c > Keyboard->Specend) {
			case escstate {
			0 =>
				if(c == 27) {
					escstate = 1;
					continue;
				}
			1 =>
				escstate = 0;
				if(c == '[') {
					escstate = 2;
					escarg = 0;
					continue;
				}
				# Bare ESC+char: deliver char as-is (fall through to route)
			2 =>
				escstate = 0;
				if(c == 'A')       c = Keyboard->Up;
				else if(c == 'B') c = Keyboard->Down;
				else if(c == 'C') c = Keyboard->Right;
				else if(c == 'D') c = Keyboard->Left;
				else if(c == 'H') c = Keyboard->Home;
				else if(c == 'F') c = Keyboard->End;
				else if(c == '1' || c == '4' || c == '5' ||
				        c == '6' || c == '7' || c == '8') {
					escarg = c - '0';
					escstate = 3;
					continue;
				} else
					continue;	# unknown: discard
			3 =>
				if(c == '~') {
					escstate = 0;
					if(escarg == 1 || escarg == 7)      c = Keyboard->Home;
					else if(escarg == 4 || escarg == 8) c = Keyboard->End;
					else if(escarg == 5)                c = Keyboard->Pgup;
					else if(escarg == 6)                c = Keyboard->Pgdown;
					else continue;
				} else if(c >= '0' && c <= '9') {
					escarg = escarg * 10 + (c - '0');
					continue;
				} else {
					escstate = 0;
					continue;
				}
			}
		}

		# Route decoded key to the focused target.
		#
		# Desktop: focus-follows-mouse over the presentation zone.
		# Mobile (accordion): the EXPANDED zone decides focus — there is
		# no mouse-follow, and pres_zone_minx is -1 there, so the desktop
		# test could never fire and every key fell through to the chat
		# zone (chat captured text even when collapsed; workspace text
		# apps like settings got nothing). Route to the active workspace
		# app when the Workspace zone is the one expanded.
		ktp := curtaskpres;
		towkapp := 0;
		if(mobile) {
			if(expanded_zone == 1 && ktp != nil && ktp.activeappid != "")
				towkapp = 1;
		} else if(pres_zone_minx > 0 && lastmousex >= pres_zone_minx &&
				lastmousex < pres_zone_maxx && ktp != nil && ktp.activeappid != "") {
			towkapp = 1;
		}
		if(towkapp) {
			routed := 0;
			<-ktp.applock;
			for(ksi := 0; ksi < ktp.nappslots; ksi++) {
				if(ktp.appslots[ksi] != nil && ktp.appslots[ksi].id == ktp.activeappid &&
						ktp.appslots[ksi].client != nil) {
					alt { ktp.appslots[ksi].focus().kbd <-= c => ; * => ; }
					routed = 1;
					break;
				}
			}
			ktp.applock <-= 1;
			if(!routed)
				alt { convKbdCh <-= c => ; * => ; }
		} else {
			alt { convKbdCh <-= c => ; * => ; }
		}
	}
}

# --- WM size tracking ---

startwmsize(): chan of Rect
{
	rchan := chan of Rect;
	fd := sys->open("/dev/wmsize", Sys->OREAD);
	if(fd == nil)
		return rchan;
	sync := chan of int;
	spawn wmsizeproc(sync, fd, rchan);
	<-sync;
	return rchan;
}

Wmsize: con 1 + 4*12;

wmsizeproc(sync: chan of int, fd: ref Sys->FD, ptr: chan of Rect)
{
	sync <-= sys->pctl(0, nil);
	b := array[Wmsize] of byte;
	while((n := sys->read(fd, b, len b)) > 0) {
		if(n < Wmsize)
			continue;	# short read — discard
		p := bytes2rect(b);
		if(p != nil)
			ptr <-= *p;
	}
}

bytes2rect(b: array of byte): ref Rect
{
	if(len b < Wmsize || int b[0] != 'm')
		return nil;
	x := int string b[1:13];
	y := int string b[13:25];
	return ref Rect((0, 0), (x, y));
}

# --- Helpers ---

r2s(r: Rect): string
{
	return sys->sprint("%d %d %d %d", r.min.x, r.min.y, r.max.x, r.max.y);
}

# menutag: the window tag in a wmclient "!reshape <tag> <reqid> <rect>"
# request.  "." is the app's own toplevel; any other tag is a secondary
# window (a Tk menu post).  Non-reshape or malformed input reads as "."
# (the caller then takes the main-window path).
menutag(s: string): string
{
	(nt, toks) := sys->tokenize(s, " ");
	if(nt < 2 || hd toks != "!reshape")
		return ".";
	return hd tl toks;
}

# menurect: the requested rect from "!reshape <tag> <reqid> <minx> <miny>
# <maxx> <maxy> [how]".  Zero rect if malformed.
menurect(s: string): Rect
{
	(nt, toks) := sys->tokenize(s, " ");
	if(nt < 7)
		return Rect((0, 0), (0, 0));
	toks = tl tl tl toks;		# skip "!reshape", tag, reqid
	x0 := int hd toks; toks = tl toks;
	y0 := int hd toks; toks = tl toks;
	x1 := int hd toks; toks = tl toks;
	y1 := int hd toks;
	return Rect((x0, y0), (x1, y1));
}

# clamptozone: keep a menu rect inside the presentation zone — clip its
# size to the zone and shift its origin so it never spills off-zone (a menu
# posted near the right/bottom edge would otherwise be created off-screen).
clamptozone(r: Rect, zone: Rect): Rect
{
	w := r.dx();
	h := r.dy();
	if(w > zone.dx()) w = zone.dx();
	if(h > zone.dy()) h = zone.dy();
	x := r.min.x;
	y := r.min.y;
	if(x + w > zone.max.x) x = zone.max.x - w;
	if(y + h > zone.max.y) y = zone.max.y - h;
	if(x < zone.min.x) x = zone.min.x;
	if(y < zone.min.y) y = zone.min.y;
	return Rect((x, y), (x + w, y + h));
}

# Product name, from /lib/lucifer/brand/name (default "InferNode").
brandname(): string
{
	n := readfile("/lib/lucifer/brand/name");
	if(n == nil)
		return "InferNode";
	while(len n > 0 && (n[len n-1] == '\n' || n[len n-1] == ' ' || n[len n-1] == '\r'))
		n = n[:len n-1];
	if(n == "")
		return "InferNode";
	return n;
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	result := "";
	buf := array[8192] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[cut:], len buf - cut);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, cut + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	if(result == "")
		return nil;
	return result;
}

provisionpatharg(line: string): string
{
	line = strip(line);
	for(i := len line - 1; i > 0; i--) {
		if(line[i] == ' ') {
			perm := line[i+1:];
			if(perm == "ro" || perm == "rw")
				return line[0:i] + ":" + perm;
			break;
		}
	}
	return line;
}

writefile(path, data: string)
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd != nil)
		sys->write(fd, array of byte data, len array of byte data);
}

hasprefix(s, pfx: string): int
{
	return len s >= len pfx && s[0:len pfx] == pfx;
}

strip(s: string): string
{
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == ' ' || s[len s - 1] == '\t'))
		s = s[0:len s - 1];
	return s;
}

strtoint(s: string): int
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	if(i >= len s)
		return -1;
	n := 0;
	for(; i < len s; i++) {
		c := s[i];
		if(c < '0' || c > '9')
			return -1;
		if(n > 214748364 || (n == 214748364 && (c - '0') > 7))
			return -1;
		n = n * 10 + (c - '0');
	}
	return n;
}

# --- Presentation zone WM namespace goroutines ---

# --- App lifecycle management ---

# An app's windows.  The zone shows one app at a time, in its tab.  An app
# that makes another toplevel -- wm/deb's Stack window, a dialog, a file
# selector -- makes another connection: one of the app's other windows.
# The tab is divided for them, not covered: they go along its bottom,
# the newest highest, each the tab's width and the height it asked for,
# together at most half the tab, the newest given its height first (the
# window just opened is the one wanting attention); a line divides them
# from the main window, which has the rest (relayout).  Nothing of the
# app is hidden, and the app is as it is under wm/wm: a dialog that
# blocks it still does.

# relayout: place app a's windows in area on scr.  A window whose place
# has changed gets a new one, and its client is told with a reshape; the
# client asking (whose request this answers) is given its window as the
# answer.  A window not yet asked for is left until it is.  force: new
# windows for all (scr is new).
relayout(a: ref AppSlot, area: Rect, scr: ref Screen, asking: ref Client, force: int): string
{
	err: string;
	y := area.max.y;
	if(hasothers(a)) {
		# heights, newest first; then placed, oldest at the bottom
		room := area.dy() / 2;
		hl: list of int;
		for(l := a.others; l != nil; l = tl l)
			hl = (hd l).h :: hl;
		hs: list of int;
		for(; hl != nil; hl = tl hl) {
			h := hd hl;
			if(h > 0) {
				if(h > room)
					h = room;
				if(h < MINOTHERH)
					h = MINOTHERH;
				room -= h;
			}
			hs = h :: hs;
		}
		for(l = a.others; l != nil; (l, hs) = (tl l, tl hs)) {
			(o, h) := (hd l, hd hs);
			if(o.h <= 0)
				continue;
			if(placewin(o.c, Rect((area.min.x, y - h), (area.max.x, y)), scr, asking, force) != nil &&
			   o.c == asking)
				err = "window creation failed";
			y -= h;
		}
		dr := Rect((area.min.x, y - DIVIDERH), (area.max.x, y));
		y -= DIVIDERH;
		if(force || a.div == nil || !a.div.r.eq(dr)) {
			a.div = scr.newwindow(dr, Draw->Refbackup, Draw->Nofill);
			if(a.div != nil)
				a.div.draw(a.div.r, bordercol, nil, (0, 0));
		}
	} else
		a.div = nil;
	if(a.client != nil &&
	   placewin(a.client, Rect(area.min, (area.max.x, y)), scr, asking, force) != nil &&
	   a.client == asking)
		err = "window creation failed";
	return err;
}

# placewin: c's window at r (relayout).
placewin(c: ref Client, r: Rect, scr: ref Screen, asking: ref Client, force: int): string
{
	old := c.image("app");
	if(old == nil && c != asking)
		return nil;
	if(!force && old != nil && (w := c.window("app")) != nil && w.r.eq(r)) {
		if(c == asking)
			c.setimage("app", old);
		return nil;
	}
	img := scr.newwindow(r, Draw->Refbackup, Draw->Nofill);
	if(img == nil)
		return "window creation failed";
	img.draw(img.r, bgcol, nil, (0, 0));
	if(old != nil) {
		# What the old window showed, where it was on the screen, until
		# the client draws the new one: an app blocked in a dialog it
		# opened (wm/deb in its file selector) cannot, and its window
		# would be blank.  The main window keeps its top left as the
		# tab divides, so it is as if cut off at the bottom.
		ow := c.window("app");
		if(!force && ow != nil && ow.img == old)
			img.draw(img.r, old, nil, img.r.min.sub(ow.r.min).add(old.r.min));
		else
			old.draw(old.r, bgcol, nil, (0, 0));	# a new screen: no ghost of it
		# the old window stays until the client takes the new one:
		# under everything, where it shows nothing
		old.bottom();
	}
	c.setimage("app", img);
	if(c != asking)
		spawn sendctlmsg(c.ctl, sys->sprint("!reshape . -1 %s", r2s(r)));
	return nil;
}

hasothers(a: ref AppSlot): int
{
	for(l := a.others; l != nil; l = tl l)
		if((hd l).h > 0)
			return 1;
	return 0;
}

# AppSlot.top: raise the app's windows, and over them one with a menu
# posted (a client with more than one window).
AppSlot.top(a: self ref AppSlot)
{
	if(a.client == nil)
		return;
	a.client.top();
	if(a.div != nil)
		a.div.top();
	menu: ref Client;
	if(len a.client.wins > 1)
		menu = a.client;
	for(l := a.others; l != nil; l = tl l) {
		(hd l).c.top();
		if(len (hd l).c.wins > 1)
			menu = (hd l).c;
	}
	if(menu != nil)
		menu.top();
}

AppSlot.bottom(a: self ref AppSlot)
{
	for(l := a.others; l != nil; l = tl l)
		(hd l).c.bottom();
	if(a.div != nil)
		a.div.bottom();
	if(a.client != nil)
		a.client.bottom();
}

# AppSlot.focus: the client the app's typing goes to.
AppSlot.focus(a: self ref AppSlot): ref Client
{
	if(a.kbd != nil)
		return a.kbd;
	return a.client;
}

# AppSlot.other: c as one of the app's other windows, nil if it is not.
AppSlot.other(a: self ref AppSlot, c: ref Client): ref Other
{
	for(l := a.others; l != nil; l = tl l)
		if((hd l).c == c)
			return hd l;
	return nil;
}

appendother(l: list of ref Other, o: ref Other): list of ref Other
{
	if(l == nil)
		return o :: nil;
	return hd l :: appendother(tl l, o);
}

# otherslot: the app c is one of the other windows of, and whether that
# app is the one shown (the focused activity's active app).
otherslot(c: ref Client): (ref AppSlot, int)
{
	for(tpi := 0; tpi < ntaskpres; tpi++) {
		tp := taskpres[tpi];
		if(tp == nil)
			continue;
		<-tp.applock;
		for(i := 0; i < tp.nappslots; i++) {
			a := tp.appslots[i];
			if(a != nil && a.other(c) != nil) {
				shown := tp.actid == actid && a.id == tp.activeappid;
				tp.applock <-= 1;
				return (a, shown);
			}
		}
		tp.applock <-= 1;
	}
	return (nil, 0);
}

# mainslot: the app whose main window c is, and whether it is shown.
mainslot(c: ref Client): (ref AppSlot, int)
{
	for(tpi := 0; tpi < ntaskpres; tpi++) {
		tp := taskpres[tpi];
		if(tp == nil)
			continue;
		<-tp.applock;
		for(i := 0; i < tp.nappslots; i++) {
			a := tp.appslots[i];
			if(a != nil && a.client == c) {
				shown := tp.actid == actid && a.id == tp.activeappid;
				tp.applock <-= 1;
				return (a, shown);
			}
		}
		tp.applock <-= 1;
	}
	return (nil, 0);
}

# dropother: c, one of an app's other windows, has gone: take it from the
# app, give its room back to the main window, and the typing if it had it.
dropother(c: ref Client, area: Rect, scr: ref Screen)
{
	(a, shown) := otherslot(c);
	if(a == nil)
		return;
	if(a.kbd == c)
		slotfocus(a, a.client, shown);
	nl: list of ref Other;
	for(l := a.others; l != nil; l = tl l)
		if((hd l).c != c)
			nl = appendother(nl, hd l);
	a.others = nl;
	relayout(a, area, scr, nil, 0);
	if(shown)
		a.top();
	else
		a.bottom();
}

# slotfocus: app a's typing goes to nc, its main window's client or one of
# its others'.  If a is the app shown, the one losing it and the one gaining
# it are told, as wm/wm tells them (Tk lights a caret by it); otherwise
# setappkbdfocus tells them when it is.
slotfocus(a: ref AppSlot, nc: ref Client, shown: int)
{
	if(nc == nil)
		return;
	oc := a.focus();
	if(nc == a.client)
		a.kbd = nil;
	else
		a.kbd = nc;
	if(oc == nc || !shown)
		return;
	if(oc != nil)
		spawn sendctlmsg(oc.ctl, "haskbdfocus 0");
	spawn sendctlmsg(nc.ctl, "haskbdfocus 1");
}

# ptrtarget: which of app a's windows the pointer at p is over: one with a
# menu posted, where the menu or its window is; else one of its other
# windows there; else the main one.
ptrtarget(a: ref AppSlot, p: Point): ref Client
{
	if(a.client != nil && len a.client.wins > 1 && a.client.contains(p))
		return a.client;
	t := a.client;
	for(l := a.others; l != nil; l = tl l) {
		c := (hd l).c;
		if(len c.wins > 1 && c.contains(p))
			return c;
		if((w := c.window("app")) != nil && w.r.contains(p))
			t = c;
	}
	return t;
}

# contentarea: the zone below its tab strip, where apps go.
contentarea(zone: Rect): Rect
{
	tabh := 0;
	if(mainfont != nil)
		tabh = mainfont.height + 13;
	if(touch && tabh < MOBILE_TAPMIN)
		tabh = MOBILE_TAPMIN;
	return Rect((zone.min.x, zone.min.y + tabh), zone.max);
}

# reshapehow: the placement in "!reshape <tag> <reqid> <rect> [how]"
# (tkclient's onscreen: place, exact, onscreen, max), nil if none.
reshapehow(s: string): string
{
	(nt, toks) := sys->tokenize(s, " ");
	if(nt < 8)
		return nil;
	for(i := 0; i < 7; i++)
		toks = tl toks;
	return hd toks;
}

# cleanupappslot: remove an app client from the slot array and delete its artifact.
#
# Called from two places:
#   1. preswmloop disconnect handler (rc == nil): client fd was closed by GC.
#   2. preswmloop req handler for "embedded-exit": app signals clean exit before
#      its goroutines die (so the ghost tab is removed immediately, not after GC).
#
# Calls c.bottom() to hide the window, compacts the slot array, clears activeappid
# if needed, and writes "delete id=<deadid>" to presentation/ctl.
# luciuisrv fires "presentation delete <id>" which nslistener delivers to lucipres.
cleanupappslot(c: ref Client)
{
	# Search ALL tasks' app slots for this client
	for(tpi := 0; tpi < ntaskpres; tpi++) {
		tp := taskpres[tpi];
		if(tp == nil)
			continue;
		<-tp.applock;
		for(ci := 0; ci < tp.nappslots; ci++) {
			if(tp.appslots[ci] != nil && tp.appslots[ci].client == c) {
				tp.appslots[ci].bottom();
				deadid := tp.appslots[ci].id;
				tp.appslots[ci] = nil;
				for(cj := ci; cj + 1 < tp.nappslots; cj++)
					tp.appslots[cj] = tp.appslots[cj + 1];
				tp.nappslots--;
				if(tp.activeappid == deadid)
					tp.activeappid = "";
				tp.applock <-= 1;
				if(tp.actid >= 0 && deadid != "")
					writetofile(sys->sprint(
						"%s/activity/%d/presentation/ctl",
						mountpt, tp.actid),
						"delete id=" + deadid);
				return;
			}
		}
		tp.applock <-= 1;
	}
}

# appreaper — process-lifecycle backstop for artifact-launched GUI apps.
#
# A read of /prog/<pid>/grpwait blocks until the app's process group
# has no Prog left.  When that read returns, the app is gone — whether
# it called exit cleanly, was killed by a note, panicked, or had any
# other terminal misfortune.  At that point we write `delete id=<id>`
# to the activity's presentation/ctl and compact the matching AppSlot.
#
# Note on duplication: preswmloop already has a `rc == nil` reaper
# that fires on wmsrv channel disconnect and calls cleanupappslot().
# Both paths converge on the same delete-id ctl write and slot
# removal, so whichever fires first wins; the other is a harmless
# no-op (luciuisrv ignores delete for an unknown id; the slot search
# returns without acting).  appreaper exists because the wmsrv-
# disconnect path turns out to be unreliable when apps exit via the
# common `postnote(kill); exit` pattern (editor.b:494 et al.).
appreaper(actid: int, id: string, grpc: chan of ref Sys->FD,
	appwm: chan of (string, chan of (string, ref Wmcontext)))
{
	# The app is gone when its process group is: /prog/<pid>/grpwait,
	# opened by launchappns once the app has a group of its own, is
	# read when the last Prog in it ends.  Its main proc's exit is not
	# the end (xenith spawns its tasks and returns from init), nor is a
	# child's (/prog/<pid>/wait answers when the first child ends: every
	# wmclient app's kbddrainer did, at once, INFR-119).  Children that
	# took groups of their own (wallet9p, webfs) are services, not it.
	gfd := <-grpc;
	if(gfd == nil) {
		sys->fprint(stderr, "lucifer: app %s: no grpwait: it is reaped when its window goes\n", id);
		return;
	}
	buf := array[32] of byte;
	sys->read(gfd, buf, len buf);
	if(actid >= 0 && id != "") {
		writetofile(
			sys->sprint("%s/activity/%d/presentation/ctl", mountpt, actid),
			"delete id=" + id);
		cleanupappslotbyid(actid, id);
	}
	# nothing of the app is left to connect: end its relay
	appwm <-= (nil, nil);
}

# cleanupappslotbyid — slot-array twin of cleanupappslot.  Same
# bookkeeping (bottom the client if it joined, remove and compact
# the slot, clear activeappid if needed), but matched on
# (actid, id) instead of on a known Client ref — because the
# appreaper path doesn't have one.
cleanupappslotbyid(actid: int, id: string)
{
	for(tpi := 0; tpi < ntaskpres; tpi++) {
		tp := taskpres[tpi];
		if(tp == nil || tp.actid != actid)
			continue;
		<-tp.applock;
		for(ci := 0; ci < tp.nappslots; ci++) {
			if(tp.appslots[ci] != nil && tp.appslots[ci].id == id) {
				tp.appslots[ci].bottom();
				tp.appslots[ci] = nil;
				for(cj := ci; cj + 1 < tp.nappslots; cj++)
					tp.appslots[cj] = tp.appslots[cj + 1];
				tp.nappslots--;
				if(tp.activeappid == id)
					tp.activeappid = "";
				tp.applock <-= 1;
				return;
			}
		}
		tp.applock <-= 1;
	}
}

# writetofile: write a string to a file path
writetofile(path, data: string): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("cannot open %s: %r", path);
	b := array of byte data;
	n := sys->write(fd, b, len b);
	if(n < 0)
		return sys->sprint("write failed: %r");
	return nil;
}

# writeappstatus: write appstatus to luciuisrv ctl and deliver event to lucipres.
# Takes explicit targetact so status updates go to the correct activity.
writeappstatus(id, status: string, targetact: int)
{
	if(targetact < 0) return;
	writetofile(sys->sprint("%s/activity/%d/presentation/ctl", mountpt, targetact),
		"appstatus id=" + id + " status=" + status);
	if(lucipres_g != nil)
		lucipres_g->deliverevent("presentation app " + id + " status=" + status);
}

# checklaunchapp: called when globallistener sees "applaunch <actid> <id>"
#
# If the new artifact has type=app, reads dispath and launches the GUI app.
# Uses the explicit targetact parameter — NEVER the global actid — so that
# apps always launch in the activity that created them.
# Also auto-centers the artifact so handleprescurrent() fires and hides all
# other apps — without this, the newly-launched app window starts at z-top
# but activeappid is never set, so subsequent "center mermaid" calls call
# hideapp("") which is a no-op, leaving the app window floating over content.
checklaunchapp(id: string, targetact: int)
{
	if(targetact < 0) return;
	base := sys->sprint("%s/activity/%d/presentation/%s", mountpt, targetact, id);
	atype := readfile(base + "/type");
	if(atype != nil) atype = strip(atype);
	if(atype != "app") return;
	dispath := readfile(base + "/dispath");
	if(dispath != nil) dispath = strip(dispath);
	if(dispath == "") return;
	# Read data field for app arguments (e.g., file path for edit)
	appdata := readfile(base + "/data");
	if(appdata != nil) appdata = strip(appdata);
	launchapp(id, dispath, appdata, targetact);
	# Auto-center the new app so handleprescurrent() hides other apps
	if(targetact >= 0)
		writetofile(sys->sprint("%s/activity/%d/presentation/ctl", mountpt, targetact),
			"center id=" + id);
}

# launchapp: allocate AppSlot, then spawn the GUI app with a per-app wmchan relay.
#
# Each app gets its own proxy wmchan.  appwmrelay intercepts the wmlib
# registration, records a token→id mapping, then forwards to the shared wmsrv.
# preswmloop's join handler looks up c.token to find the artifact id, so the
# mapping is correct regardless of the order apps happen to join.
# Allowed dis path prefixes for GUI app launch.  Prevents arbitrary module execution
# via crafted artifact dispath fields from the LLM agent.
# Each entry must end with '/'.
ALLOWED_PREFIXES: array of string;

initallowed()
{
	ALLOWED_PREFIXES = array[] of {
		"/dis/wm/",
		"/dis/xenith/",
	};
}

validdispath(path: string): int
{
	if(path == nil || len path == 0)
		return 0;
	# Must start with one of the allowed prefixes
	ok := 0;
	for(i := 0; i < len ALLOWED_PREFIXES; i++) {
		pfx := ALLOWED_PREFIXES[i];
		if(len path >= len pfx && path[0:len pfx] == pfx) {
			ok = 1;
			break;
		}
	}
	if(!ok)
		return 0;
	# Must end with .dis
	if(len path < 4 || path[len path - 4:] != ".dis")
		return 0;
	# Reject control characters and whitespace
	for(i = 0; i < len path; i++) {
		c := path[i];
		if(c <= ' ' || c == 16r7F)
			return 0;
	}
	# No path traversal (.., //, or /. components)
	for(i = 0; i < len path - 1; i++) {
		if(path[i] == '.' && path[i+1] == '.')
			return 0;
		if(path[i] == '/' && path[i+1] == '/')
			return 0;
		if(path[i] == '/' && path[i+1] == '.' &&
				(i+2 >= len path || path[i+2] == '/'))
			return 0;
	}
	return 1;
}

launchapp(id, dispath, appdata: string, targetact: int)
{
	# Validate dispath against whitelist
	if(!validdispath(dispath)) {
		sys->fprint(stderr, "lucifer: blocked load of %s: not in allowed path\n", dispath);
		writeappstatus(id, "dead", targetact);
		return;
	}
	# Mobile accordion: a collapsed Workspace zone is a 1×1 sentinel
	# sub-image, so presscr is 1×1 and any window an app allocates on
	# it insets to a zero rect — newwindow returns nil and the app
	# nil-derefs w.image (Segmentation violation) during init.  Expand
	# the Workspace before the app's window registers so it has a real
	# drawing surface.  This is also the right UX: launching an app
	# means the user wants to see it.
	#
	# setexpandedzone() only *queues* the relayout (mainloop runs
	# handleresize, which rebuilds presscr and pushes it to preswmloop
	# via presRszCh).  We must let that fully settle before allocating
	# the app's window: if the app joins preswmloop while the resize is
	# in flight, preswmloop doesn't reshape its existing clients and
	# the zone renders as an unpainted (white) full-size surface.  Wait
	# for presscr to reach full size before proceeding.
	if(mobile) {
		setexpandedzone(1);
		for(tries := 0; tries < 200; tries++) {
			if(presscr != nil && presscr.image != nil &&
					presscr.image.r.dx() > 100)
				break;
			sys->sleep(10);
		}
		# Small extra settle so preswmloop has reshaped lucipres's
		# window (and redrawn the tab strip) before the app joins.
		sys->sleep(150);
	}
	# Find or create the target task's presentation state
	tp := lookuptaskpres(targetact);
	if(tp == nil && actdeleted(targetact)) {
		# Deleted (teardowntask has been or is being run): don't bring
		# its presentation state back for a late launch.
		writeappstatus(id, "dead", targetact);
		return;
	}
	if(tp == nil) {
		# Activity created by agent spawn or other non-GUI path — create on demand
		tp = newtaskpres(targetact);
		if(tp != nil) {
			spawn joinrelay(tp, mainjoin);
			spawn reqrelay(tp, mainreq);
		}
	}
	if(tp == nil) {
		sys->fprint(stderr, "lucifer: cannot create task pres for activity %d\n", targetact);
		writeappstatus(id, "dead", targetact);
		return;
	}
	# Allocate AppSlot in the TASK's array (client filled in later by preswmloop)
	<-tp.applock;
	if(tp.nappslots >= MAXAPPSLOTS) {
		tp.applock <-= 1;
		sys->fprint(stderr, "lucifer: max app slots reached, cannot launch %s\n", dispath);
		writeappstatus(id, "dead", targetact);
		return;
	}
	tp.appslots[tp.nappslots] = ref AppSlot(id, targetact, nil, -1, nil, nil, nil);
	tp.nappslots++;
	tp.applock <-= 1;
	# Load the GUI app module
	guimod := load GuiApp dispath;
	if(guimod == nil) {
		sys->fprint(stderr, "lucifer: cannot load %s: %r\n", dispath);
		writeappstatus(id, "dead", targetact);
		return;
	}
	# Create per-app proxy wmchan targeting this TASK's wmsrv
	appwm := chan of (string, chan of (string, ref Wmcontext));
	spawn appwmrelay(tp, id, appwm);
	newctxt := ref Draw->Context(display, presscr, appwm);
	appargs: list of string;
	if(appdata != nil && appdata != "") {
		# Tokenize appdata so multi-flag strings like "-c 1 -E"
		# arrive as separate list elements (argopt expects one flag per element).
		(nil, datatl) := sys->tokenize(appdata, " \t");
		appargs = dispath :: datatl;
	} else
		appargs = dispath :: nil;
	# Spawn app in a forked namespace where /chan/wmctl → task's wmsrv.
	# launchappns also spawns a /prog/<pid>/wait reaper so the artifact
	# tab is cleaned up when the app exits — see INFR-118.  Without
	# this, apps that quit via their own in-menu Exit (postnote+exit
	# pattern in editor.b:494, clock.b:87, …) sometimes don't disconnect
	# their wmsrv channel cleanly, preswmloop's "rc == nil" reaper never
	# fires, and the tab persists in the presentation zone.
	spawn launchappns(tp, guimod, newctxt, appargs, id, appwm);
	writeappstatus(id, "running", targetact);
}

# launchappns: spawn a GUI app in a FORKNS namespace where /chan/wmctl
# is bound to the target task's wmsrv.  The app opens /chan/wmctl as
# usual — the namespace resolves it to the correct per-task server.
#
# Before handing off to the app, spawn an appreaper that blocks on
# /prog/<this-pid>/wait and tears down the artifact + AppSlot when
# the app proc exits — the Plan-9 lifecycle-plumbing backstop for
# apps whose in-menu Exit doesn't cleanly disconnect their wmsrv
# channel (see INFR-118).  Capturing the pid here, before the app's
# own pctl(NEWPGRP) call, gives us the canonical proc to wait on.
launchappns(tp: ref TaskPres, guimod: GuiApp,
	ctxt: ref Draw->Context, args: list of string, id: string,
	appwm: chan of (string, chan of (string, ref Wmcontext)))
{
	pid := sys->pctl(0, nil);
	# The reaper is spawned before the app's group is made, so it is not
	# in it; the group's grpwait is opened after, so it is the app's.
	grpc := chan of ref Sys->FD;
	spawn appreaper(tp.actid, id, grpc, appwm);
	# The app's own process group, so ending its activity can kill it
	# and everything it spawned without touching Lucifer's.
	sys->pctl(Sys->NEWPGRP, nil);
	grpc <-= sys->open(sys->sprint("/prog/%d/grpwait", pid), Sys->OREAD);
	setslotpid(tp, id, pid);
	# Activity 0 uses the default /chan/wmctl — no FORKNS needed.
	# Child tasks use /chan/wmctl.N and need FORKNS + bind so apps
	# find the task's wmsrv at the well-known /chan/wmctl path.
	if(tp.actid != 0) {
		sys->pctl(Sys->FORKNS, nil);
		wmname := "wmctl." + string tp.actid;
		srcpath := "/chan/" + wmname;
		# Verify source file exists before bind
		sys->bind(srcpath, "/chan/wmctl", Sys->MREPL);
		# no activity's windows, this one's included: an empty srv
		# instance over /mnt/wsys hides every /mnt/wsys/<id> mount
		sys->bind("#s", "/mnt/wsys", Sys->MREPL);
	}
	guimod->init(ctxt, args);
}

# appwmrelay: per-app goroutine that intercepts the app's wmlib
# registrations (token string, reply channel) from its proxy wmchan,
# records a token→id mapping under the task's applock, then forwards each
# to the task's wmchan so the task's wmsrv processes the join.
#
# Every one of them, not just the first: each tkclient->toplevel is a
# registration of its own, and an app may make several (wm/deb its Stack
# window as well as its main one, any app a dialog).  Reading only the
# first left the second wmlib->connect blocked in its send for good, so
# wm/deb never got as far as putting its main window on screen.  The
# first is the app's slot; preswmloop makes the rest its other windows.
# appreaper ends the relay, with a nil reply channel, once the app is gone.
appwmrelay(tp: ref TaskPres, id: string, appwm: chan of (string, chan of (string, ref Wmcontext)))
{
	for(;;) {
		(tokenstr, rc) := <-appwm;
		if(rc == nil)
			return;
		tok := int tokenstr;
		<-tp.applock;
		addpendingtask(tp, tok, id);
		tp.applock <-= 1;
		tp.wmchan <-= (tokenstr, rc);
	}
}

# infrawmrelay: appwmrelay for lucipres and presrender.  Records the
# token of the one registration on its proxy wmchan, then forwards it to
# activity 0's wmsrv, whose join preswmloop then knows by that token.
infrawmrelay(name: string, wm, dst: chan of (string, chan of (string, ref Wmcontext)))
{
	(tokenstr, rc) := <-wm;
	if(name == "lucipres")
		lucipretoken = int tokenstr;
	else
		presrendertoken = int tokenstr;
	dst <-= (tokenstr, rc);
}

# addpendingtask: register a token→id mapping in the task's pending arrays
# (caller must hold tp.applock).
addpendingtask(tp: ref TaskPres, token: int, id: string)
{
	if(tp.npendingtokens < MAXTOKENPENDING) {
		tp.pendingtokens[tp.npendingtokens] = token;
		tp.pendingids[tp.npendingtokens] = id;
		tp.npendingtokens++;
	}
}

# Legacy addpending/poppending — operate on module globals (curtaskpres aliases).
# These will be removed once all callers migrate to task-aware variants.
addpending(token: int, id: string)
{
	if(npendingtokens < MAXTOKENPENDING) {
		pendingtokens[npendingtokens] = token;
		pendingids[npendingtokens] = id;
		npendingtokens++;
	}
}

# poppending: look up and remove a token→id mapping (caller must hold applock).
# Returns "" if no mapping found.
poppending(token: int): string
{
	for(i := 0; i < npendingtokens; i++) {
		if(pendingtokens[i] == token) {
			id := pendingids[i];
			for(j := i; j < npendingtokens - 1; j++) {
				pendingtokens[j] = pendingtokens[j+1];
				pendingids[j] = pendingids[j+1];
			}
			npendingtokens--;
			return id;
		}
	}
	return "";
}

# showapp: bring app window to front of the Screen z-stack (in front of lucipres).
#
# Uses Client.top() — the correct Inferno WM z-order primitive.
# Do NOT use Client.unhide() — it is an empty stub in wmsrv.b.
# Do NOT create a new window via Screen.newwindow() — each app has exactly ONE
# window allocated at first !reshape; creating more causes ghost windows.
showapp(id: string)
{
	if(id == "" || curtaskpres == nil) return;
	tp := curtaskpres;
	<-tp.applock;
	for(si := 0; si < tp.nappslots; si++) {
		if(tp.appslots[si] != nil && tp.appslots[si].id == id) {
			tp.appslots[si].top();
			tp.applock <-= 1;
			return;
		}
	}
	tp.applock <-= 1;
}

# hideapp: send app window to the bottom of the Screen z-stack (behind lucipres).
#
# Uses Client.bottom() — the correct Inferno WM z-order primitive.
# Do NOT use Client.hide() — it is an empty stub in wmsrv.b.
# Do NOT use a 1×1 offscreen rect — Screen.newwindow() checks that the rect fits
# within the backing image; coordinates outside pressubimg.r return nil.
hideapp(id: string)
{
	if(id == "" || curtaskpres == nil) return;
	tp := curtaskpres;
	<-tp.applock;
	for(si := 0; si < tp.nappslots; si++) {
		if(tp.appslots[si] != nil && tp.appslots[si].id == id) {
			tp.appslots[si].bottom();
			tp.applock <-= 1;
			return;
		}
	}
	tp.applock <-= 1;
}

# enforcepreszorder: single source of truth for presentation z-order on
# the shared presscr.  All apps across all activities live on one Screen,
# and the desync bugs (wrong window visible, previous app peeking through)
# all stem from ad-hoc top()/bottom() calls racing each other across the
# launch / center / activity-switch / resize paths.  This re-asserts the
# invariant deterministically, regardless of how we got here:
#
#   focused-activity active app   (z-top, fully covers the content area)
#   lucipres                      (beneath it; covers every other window)
#   all other app windows         (bottomed: this activity's inactive apps
#                                  AND every background activity's apps)
#
# Safe to call after any z-perturbing operation.
enforcepreszorder()
{
	# 1. Bottom every app window in every activity.
	for(ti := 0; ti < ntaskpres; ti++) {
		etp := taskpres[ti];
		if(etp == nil)
			continue;
		<-etp.applock;
		for(ai := 0; ai < etp.nappslots; ai++)
			if(etp.appslots[ai] != nil && etp.appslots[ai].client != nil)
				etp.appslots[ai].bottom();
		etp.applock <-= 1;
	}
	# 1b. Bottom the presrender window by default; it's raised in step 3
	# only when the current artifact is content.
	if(presrenderclient != nil)
		presrenderclient.bottom();
	# 2. lucipres above all bottomed app windows.
	if(lucipresclient != nil)
		lucipresclient.top();
	# 3. Focused activity's active app above lucipres (if it has joined),
	# OR the presrender content window when the current artifact is content.
	if(curtaskpres != nil && curtaskpres.activeappid != "") {
		ctp := curtaskpres;
		<-ctp.applock;
		for(ai := 0; ai < ctp.nappslots; ai++)
			if(ctp.appslots[ai] != nil && ctp.appslots[ai].client != nil &&
					ctp.appslots[ai].id == ctp.activeappid)
				ctp.appslots[ai].top();
		ctp.applock <-= 1;
	} else if(showpresrender && presrenderclient != nil) {
		presrenderclient.top();
	}
}

# askapp: ask an app to go, as wm/wm's Delete does.  Its tab goes when it
# has (appreaper); one that stays, its changes not saved, keeps it.
askapp(id: string)
{
	if(id == "" || curtaskpres == nil)
		return;
	tp := curtaskpres;
	<-tp.applock;
	for(si := 0; si < tp.nappslots; si++) {
		a := tp.appslots[si];
		if(a != nil && a.id == id && a.client != nil)
			spawn sendctlmsg(a.client.ctl, "exit");
	}
	tp.applock <-= 1;
}

# killgroup: end the process group numbered gid if it has not gone of
# itself in three seconds.
killgroup(gid: int)
{
	gone := chan[1] of int;
	spawn waitgrp(gid, gone);
	tick := chan[1] of int;
	spawn timer(tick, 3000);
	alt {
	<-gone =>
		;
	<-tick =>
		writetofile(sys->sprint("/prog/%d/ctl", gid), "killgrp");
	}
}

# killapp: terminate the app process and free its AppSlot.
#
# Sends bottom() first so the app window disappears immediately while the
# "exit" message is in flight.  "exit" causes wmsrv to disconnect the client;
# the req handler in preswmloop clears appslots[].client on disconnect.
#
# TODO: when an app crashes (no orderly exit), its client may linger in appslots
#       with client != nil but the goroutine dead.  Add a watchdog that clears
#       dead slots by detecting that client.ctl is closed (rc == nil in req).
killapp(id: string)
{
	if(id == "" || curtaskpres == nil) return;
	tp := curtaskpres;
	<-tp.applock;
	for(si := 0; si < tp.nappslots; si++) {
		if(tp.appslots[si] != nil && tp.appslots[si].id == id) {
			if(tp.appslots[si].client != nil) {
				# Send to back before exit so it's invisible immediately
				tp.appslots[si].bottom();
				alt { tp.appslots[si].client.ctl <-= "exit" => ; * => ; }
			}
			# one that stays (its changes not saved) would be left
			# running with no window or tab to reach it by
			if(tp.appslots[si].pid > 0)
				spawn killgroup(tp.appslots[si].pid);
			tp.appslots[si] = nil;
			# Compact slot array
			for(ci := si; ci + 1 < tp.nappslots; ci++)
				tp.appslots[ci] = tp.appslots[ci + 1];
			tp.nappslots--;
			if(tp.activeappid == id)
				tp.activeappid = "";
			tp.applock <-= 1;
			return;
		}
	}
	tp.applock <-= 1;
}

# handleprescurrent: called when "presentation current" event fires.
#
# Reads the artifact id from /presentation/current and determines whether
# it's a GUI app or a standard artifact (mermaid, markdown, etc.).
#
# App tab selected:
#   Hide all OTHER running apps (bottom()), show the selected one (top()),
#   update activeappid.  Mouse events in the content area go to activeappid's
#   client (see preswmloop mouse routing).
#
# Non-app tab selected (mermaid, markdown, pdf, …):
#   Hide ALL running apps.  lucipres draws the artifact in the content area.
#   activeappid is cleared so mouse events go to lucipres.
#
# Critical: MUST iterate all appslots, not just activeappid.  Before this was
# fixed, centering mermaid called hideapp("") which is a no-op, leaving whichever
# app was last-top still floating over the presentation content.
# Deliver keyboard focus to the active presentation app.  Sends
# "haskbdfocus 0" to the previously focused app and "haskbdfocus 1" to the
# new one over its client ctl; the stock tkclient loop turns that into
# "focus -global", which sets TkTop->focused so text widgets show their
# caret.  A no-op id ("") is skipped.  Safe to send to any app: a widget
# with nothing focusable just ignores it.
setappkbdfocus(tp: ref TaskPres, oldid, newid: string)
{
	if(tp == nil)
		return;
	<-tp.applock;
	for(i := 0; i < tp.nappslots; i++) {
		as := tp.appslots[i];
		if(as == nil || as.client == nil)
			continue;
		# Spawn a BLOCKING send rather than a non-blocking alt: at app
		# creation the client may not be reading its ctl yet, and a dropped
		# "haskbdfocus 1" left the app with focused==0 and no caret — the
		# intermittent-cursor race. A spawned send lands as soon as the app
		# starts servicing ctl.
		if(oldid != "" && as.id == oldid)
			spawn sendctlmsg(as.focus().ctl, "haskbdfocus 0");
		if(newid != "" && as.id == newid)
			spawn sendctlmsg(as.focus().ctl, "haskbdfocus 1");
	}
	tp.applock <-= 1;
}

# Blocking ctl send, spawned so a not-yet-ready app doesn't drop the message.
sendctlmsg(ctl: chan of string, msg: string)
{
	ctl <-= msg;
}

handleprescurrent()
{
	if(actid < 0 || curtaskpres == nil) return;
	tp := curtaskpres;
	s := readfile(sys->sprint("%s/activity/%d/presentation/current", mountpt, actid));
	if(s == nil) return;
	newid := strip(s);
	# Check type of newly-centered artifact
	atype := readfile(sys->sprint("%s/activity/%d/presentation/%s/type",
		mountpt, actid, newid));
	if(atype != nil) atype = strip(atype);
	# Update which app (if any) is active for the focused activity, then
	# let enforcepreszorder() re-assert the whole z-stack.  (Previously
	# this hand-rolled the hide/show with a `newid != activeappid`
	# short-circuit, which left the z-order desynced whenever an app
	# joined or was reallocated out of band — the wrong-window-visible
	# bug.  Always enforcing is idempotent and race-proof.)
	oldactive := tp.activeappid;
	<-tp.applock;
	if(atype == "app")
		tp.activeappid = newid;
	else
		tp.activeappid = "";
	newactive := tp.activeappid;
	tp.applock <-= 1;
	# Hand keyboard focus to the newly active app (and drop it from the old
	# one) the way a real wmsrv does on focus change (wm.b sends the same
	# "haskbdfocus" ctl).  Without this an app's TkTop->focused stays 0, so
	# tkhaskeyfocus() is false and text widgets never light their insertion
	# caret or focus highlight — the "no visible cursor" symptom.
	if(oldactive != newactive)
		setappkbdfocus(tp, oldactive, newactive);
	# Content now renders INLINE in lucipres again (restored 2026-07-05):
	# the presrender split revealed its window via z-order but loaded it via
	# a droppable event, and the two desynced on real displays ("No
	# content").  So the presrender content window is never raised — lucipres
	# stays topped and both draws the content and receives its pointer input.
	# presrender is left spawned but inert; removing its spawn/join is a
	# follow-up cleanup.
	showpresrender = 0;
	# Reveal/hide the soft keyboard to match the focused workspace app —
	# but only while the Workspace zone is the one on screen, else the
	# chat zone owns the keyboard. Only genuine text apps raise it (not
	# every kbd-subscribing app — see istextapp). reqkbd no-ops off mobile.
	appkbdwant = 0;		# the new app says again if a field of its has focus
	if(!mobile || expanded_zone == 1) {
		if(atype == "app" && istextapp(newid))
			reqkbd(1);
		else
			reqkbd(0);
	}
	enforcepreszorder();
}
