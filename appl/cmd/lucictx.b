implement LuciCtx;

#
# lucictx - Context zone for Lucifer
#
# Receives a sub-Image from the WM tiler (lucifer) and renders the
# context zone into it.  Runs as an independent goroutine.
# Handles resource mounting/unmounting, tool management, and namespace binding.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Font, Point, Rect, Image, Display, Screen, Pointer: import draw;

include "lucitheme.m";

include "menu.m";

include "plumbmsg.m";
	plumbmod: Plumbmsg;
	Msg: import plumbmod;

LuciCtx: module
{
	PATH: con "/dis/lucictx.dis";
	init: fn(img: ref Draw->Image, dsp: ref Draw->Display,
	         font: ref Draw->Font,
	         mountpt: string, actid: int,
	         mouse: chan of ref Draw->Pointer,
	         evch:  chan of string,
	         rsz:   chan of ref Draw->Image,
	         req:   chan of string);
};

# Resource activity fade timeout (ms) - how long after last use
# to keep showing active indicator
RES_ACTIVE_FADE_MS: con 4000;

# --- ADTs ---

PinnedPath: adt {
	label:   string;
	srcpath: string;
	mntdir:  string;
	perm:    string;  # "ro", "rw" or "live" — from /tool/paths
};

Resource: adt {
	path:	string;
	label:	string;
	rtype:	string;
	status:	string;
	via:	string;
	lastused: int;
};

Gap: adt {
	desc:	string;
	relevance: string;
};

BgTask: adt {
	label:	string;
	status:	string;
	progress: string;
};

# An agent this one made or was lent: a line of tools9p's agents/ctl
Subagent: adt {
	id:	string;
	status:	string;		# starting, ready, busy, answered, late
	path:	string;		# a lent one's, or nil
};

CatalogEntry: adt {
	name:	string;
	desc:	string;
	rtype:	string;
	mntpath: string;
	dial:	string;
};

NsEntry: adt {
	path:	string;		# /dev/time
	label:	string;		# System Clock
	perm:	string;		# ro, rw, cow
	mounted: int;		# 1 = accessible, 0 = not present
};

Attr: adt {
	key: string;
	val: string;
};

# --- Module-level state ---

stderr: ref Sys->FD;
mainwin: ref Image;
backbuf: ref Image;		# off-screen back buffer for double-buffered redraw
display_g: ref Display;
mainfont: ref Font;
mountpt_g: string;
actid_g := -1;

# Colors
bgcol: ref Image;
accentcol: ref Image;
textcol: ref Image;
text2col: ref Image;
dimcol: ref Image;
labelcol: ref Image;
greencol: ref Image;
yellowcol: ref Image;
redcol: ref Image;
progbgcol: ref Image;
progfgcol: ref Image;

menumod: Menu;
Popup: import menumod;

# Context state
resources: list of ref Resource;
gaps: list of ref Gap;
subagents: list of ref Subagent;
notice: string;			# why the last change asked for was refused
bgtasks: list of ref BgTask;
catalog: list of ref CatalogEntry;
nsmanifest: list of ref NsEntry;
agentname := "Agent";
username := "user";

# Section expand/collapse state
agentns_expanded := 1;
toolsec_expanded := 1;
toolavail_expanded := 0;
userns_expanded := 0;

# Tool management state
activetoolset: list of string;
toolmount_g: string;		# "/tool" for activity 0, "/tool.N" for child N
knowntoolnames: list of string;
pinnedpaths: list of ref PinnedPath;

# Path and tool change tracking for timer-based namespace refresh
watchmount := "";	# the toolctl tree whose event file toolwatch reads, or nil
watchpid := -1;
fading := 0;		# fadetimer running

# Channel references (for filebrowser access)
mousech_g: chan of ref Pointer;
ctxreqch_g: chan of string;
rszch_g: chan of ref Image;
evch_g: chan of string;	# INFR-28: also exposed to filebrowser so it
			# can process theme events without losing them
			# while the modal is open

# Scroll state for context zone
ctx_scroll := 0;		# pixel offset from top (0 = no scroll)
ctx_content_height := 0;	# total content height in pixels (set by drawcontext)

# Section header rects
agentnshdrrect: Rect;
toolsechdrrect: Rect;
toolavailhdrrect: Rect;
usernshdrrect: Rect;

# Agent namespace entry rects (populated by drawcontext each frame)
nsentryrects: array of Rect;
nnsentryrects := 0;
nsentry_pathrects: array of Rect;	# clickable path portion
nsentry_badgerects: array of Rect;	# clickable [ro]/[rw] permission badge

# Catalog entry rects (for unmounted catalog entries at bottom of agent NS)
ctxentryrects: array of Rect;
nctxentryrects := 0;

# Tool section rects, and beside each the tool drawn there: a row is
# found by its rectangle and acted on by its name.  The rows are drawn
# most recently used first, and a click used to count down the list as
# tools9p gives it instead, so Remove on a row took away another tool.
toolplusrects: array of Rect;
toolplusnames: array of string;
ntoolplusrects := 0;
toolentryrects: array of Rect;
toolentrynames: array of string;
ntoolentryrects := 0;

# The rows of the agents it has made, and their ids
agentrects: array of Rect;
agentids: array of string;
nagentrects := 0;

# The path of each agent namespace entry drawn, beside nsentryrects.
nsentrypaths: array of string;

# What a point of the zone is on (hit).
Hnone, Hnshdr, Htoolhdr, Havailhdr, Htool, Hplus, Hbadge, Hpath, Huserhdr, Hbrowse, Hagent: con iota;

# Browse rect (inside user namespace)
browserect: Rect;
mobile := 0;		# /env/infmobile=1 — floor browser/list rows at a tap target
TAPMIN: con 132;	# 44pt at a 3x device
Dragmin: con 10;	# px a press moves before it is a drag (a scroll), not a tap

# File browser state (module-level to avoid stack allocation in inner loop)
brow_dirrects:  array of Rect;
brow_dirnames:  array of string;
brow_ndirs := 0;
brow_filerects: array of Rect;
brow_filenames: array of string;
brow_nfiles := 0;
brow_backrect:   Rect;
brow_bindrect:   Rect;
brow_cancelrect: Rect;
brow_maxscroll := 0;

# --- init ---

init(img: ref Draw->Image, dsp: ref Draw->Display,
     font: ref Draw->Font,
     mountpt: string, actid: int,
     mouse: chan of ref Draw->Pointer,
     evch:  chan of string,
     rsz:   chan of ref Draw->Image,
     req:   chan of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	stderr = sys->fildes(2);

	mainwin = img;
	display_g = dsp;
	mainfont = font;
	mountpt_g = mountpt;
	actid_g = actid;

	# KLUDGE-MOBILE-ACCORDION-INFR-119 — floor browser/list rows at a 44pt
	# finger tap target on mobile (same env var lucifer.b reads).
	(mok, mst) := sys->stat("/env/infmobile");
	if(mok == 0 && mst.length > big 0) {
		mfd := sys->open("/env/infmobile", Sys->OREAD);
		if(mfd != nil) {
			mbuf := array[16] of byte;
			mn := sys->read(mfd, mbuf, len mbuf);
			if(mn > 0 && mbuf[0] == byte '1')
				mobile = 1;
		}
	}
	mousech_g = mouse;
	ctxreqch_g = req;
	rszch_g = rsz;
	evch_g = evch;

	# Create colors from theme
	lucitheme := load Lucitheme Lucitheme->PATH;
	if(lucitheme == nil) {
		sys->fprint(stderr, "lucictx: cannot load lucitheme: %r\n");
		return;
	}
	th := lucitheme->gettheme();
	bgcol = dsp.color(th.bg);
	accentcol = dsp.color(th.accent);
	textcol = dsp.color(th.text);
	text2col = dsp.color(th.text2);
	dimcol = dsp.color(th.dim);
	labelcol = dsp.color(th.label);
	greencol = dsp.color(th.green);
	yellowcol = dsp.color(th.yellow);
	redcol = dsp.color(th.red);
	progbgcol = dsp.color(th.progbg);
	progfgcol = dsp.color(th.progfg);

	# Load menu module
	menumod = load Menu Menu->PATH;
	if(menumod == nil)
		sys->fprint(stderr, "lucictx: cannot load menu: %r\n");
	else
		menumod->init(display_g, mainfont);

	# Initialize tool management state — sync from running tools9p
	updatetoolmount();
	reloadtools();
	# With no tools9p yet there is no list: the first event reads it.
	# (A list was made up here and shown as Active, whatever the agent
	# had.)
	toolsec_expanded = 1;
	toolavail_expanded = 0;
	knowntoolnames = scantoolcatalog();
	pinnedpaths = nil;
	agentns_expanded = 1;
	userns_expanded = 0;

	# Load agent name and user name
	loadagentname();
	un := readfile("/dev/user");
	if(un != nil && un != "")
		username = strip(un);

	if(actid >= 0)
		loadcontext();
	loadpinnedpaths();
	loadmanifest();

	redrawctx();

	# tools9p says when its lists change (#1020); nothing is polled
	startwatch(evch);
	startfade(evch);

	# Event loop
	prevbuttons := 0;
	# Touch drag-scroll state. The wheel events above (button bits 8 / 16)
	# are how desktop scrolling reaches us; iOS SDL3 touch synthesizes a
	# button-1 press + drag, so we have to detect a sustained vertical
	# motion under button-1 and convert it into ctx_scroll deltas
	# ourselves. To keep tap-on-headers working we DEFER click handlers
	# to button-1 release and skip them if the gesture committed to a
	# drag (|delta| > Dragmin).
	press_xy: Draw->Point;
	presskind := Hnone;	# what the press was on, as drawn then
	pressname: string;
	drag_lasty := 0;
	dragstarted := 0;
	for(;;) alt {
	p := <-mouse =>
		wasdown := prevbuttons;
		prevbuttons = p.buttons;

		# Mouse wheel: scroll context zone (desktop / external mouse)
		if(p.buttons & 8) {
			scrollstep := mainfont.height + 2;
			if(ctx_scroll >= scrollstep)
				ctx_scroll -= scrollstep;
			else
				ctx_scroll = 0;
			redrawctx();
			continue;
		}
		if(p.buttons & 16) {
			scrollstep := mainfont.height + 2;
			maxscroll := ctx_content_height - mainwin.r.dy();
			if(maxscroll < 0)
				maxscroll = 0;
			ctx_scroll += scrollstep;
			if(ctx_scroll > maxscroll)
				ctx_scroll = maxscroll;
			redrawctx();
			continue;
		}

		# Button-1 PRESS: record position, defer the click decision
		# until release. The bitmask test (& 1) rather than strict
		# equality (== 1) — on mobile (iOS SDL3 touch synthesis),
		# pointer events can carry additional state bits alongside
		# the press bit, so `== 1` silently drops legitimate taps.
		if((p.buttons & 1) && !(wasdown & 1)) {
			press_xy = p.xy;
			if(notice != nil) {
				# read: the rows move up now, before the press is placed
				notice = nil;
				redrawctx();
			}
			(presskind, pressname) = hit(p.xy);
			drag_lasty = p.xy.y;
			dragstarted = 0;
			continue;
		}

		# Button-1 HELD + MOVED: check whether the touch has
		# committed to a drag, and if so apply ctx_scroll deltas.
		# Standard touch scroll: drag DOWN moves content DOWN
		# (ctx_scroll decreases); drag UP moves content UP
		# (ctx_scroll increases). delta = p.xy.y - drag_lasty.
		if((p.buttons & 1) && (wasdown & 1)) {
			if(!dragstarted) {
				total_dy := p.xy.y - press_xy.y;
				if(total_dy < 0) total_dy = -total_dy;
				if(total_dy > Dragmin)
					dragstarted = 1;
			}
			if(dragstarted) {
				delta := p.xy.y - drag_lasty;
				new_scroll := ctx_scroll - delta;
				maxscroll := ctx_content_height - mainwin.r.dy();
				if(maxscroll < 0) maxscroll = 0;
				if(new_scroll < 0) new_scroll = 0;
				if(new_scroll > maxscroll) new_scroll = maxscroll;
				if(new_scroll != ctx_scroll) {
					ctx_scroll = new_scroll;
					redrawctx();
				}
				drag_lasty = p.xy.y;
			}
			continue;
		}

		# Button-1 RELEASE: if the gesture stayed within Dragmin
		# treat it as a tap and run the click handlers at the PRESS
		# location (press_xy). If it dragged, just reset state — the
		# scroll already happened on the held branch above.
		#
		# Button 1 going up as button 3 goes down is a finger held
		# still (os/init/touch.b, emu/port/draw-sdl3.c): the context
		# menu below, not a tap as well.
		if(!(p.buttons & 1) && (wasdown & 1) && (p.buttons & 4)) {
			dragstarted = 0;
		} else if(!(p.buttons & 1) && (wasdown & 1)) {
			if(dragstarted) {
				dragstarted = 0;
				continue;
			}
			# What is under the press now.  The zone is drawn again at
			# every event (an agent's every tool call is one), so between
			# press and release the rows can move: a tap acts only if it
			# is still on what it was put down on.
			(kind, name) := hit(press_xy);
			if(kind != presskind || name != pressname)
				kind = Hnone;
			case kind {
			Hnshdr =>
				agentns_expanded = !agentns_expanded;
				redrawctx();
			Htoolhdr =>
				toolsec_expanded = !toolsec_expanded;
				redrawctx();
			Havailhdr =>
				toolavail_expanded = !toolavail_expanded;
				redrawctx();
			Htool =>
				# Active tool: remove on a click anywhere on its row
				removetool(name);
			Hplus =>
				# Loadable tool: add on a click anywhere on its row
				addtool(name);
			Hbadge =>
				# [ro]/[rw] badge of a path the user bound: toggle it
				ppb := findpinnedpath(name);
				if(ppb != nil) {
					if(ppb.perm == "ro")
						setpathperm(ppb, "rw");
					else
						setpathperm(ppb, "ro");
				}
			Hpath =>
				# open the file or browse the directory
				openpath(name);
			Huserhdr =>
				userns_expanded = !userns_expanded;
				redrawctx();
			Hbrowse =>
				fpath := filebrowser("/");
				if(fpath != nil && fpath != "")
					bindpath(fpath);
				prevbuttons = 0;
				redrawctx();
			}
		}

		# Button-3: context menus
		if((p.buttons & 4) != 0 && (wasdown & 4) == 0) {
			# Tool entry right-click
			(rkind, rname) := hit(p.xy);
			if(rkind == Htool) {
				if(menumod != nil) {
					titems := array[] of {"Remove"};
					tpop := menumod->new(titems);
					tres := tpop.show(mainwin, p.xy, mouse);
					# the row named when the menu came up, wherever
					# the rows are by now
					if(tres == 0)
						removetool(rname);
					redrawctx();
				}
				prevbuttons = 0;
			}

			# An agent it made: end it, and every agent below it
			if(rkind == Hagent && menumod != nil) {
				apop := menumod->new(array[] of {"Close agent"});
				if(apop.show(mainwin, p.xy, mouse) == 0)
					ctlwrite(toolctlmount() + "/agents/ctl", "close " + rname);
				loadsubagents();
				redrawctx();
				prevbuttons = 0;
			}

			# Agent NS entry right-click: what a path the user bound may
			# be given instead, or unbind it (not infrastructure)
			nspath := nsrowat(p.xy);
			if(rkind != Htool && rkind != Hagent && nspath != nil && menumod != nil) {
				pp2 := findpinnedpath(nspath);
				if(pp2 != nil) {
					perms := array[2] of string;
					nitems := array[3] of string;
					np := 0;
					for(pl := "ro" :: "rw" :: "live" :: nil; pl != nil; pl = tl pl)
						if(hd pl != pp2.perm && np < len perms) {
							perms[np] = hd pl;
							nitems[np++] = permitem(hd pl);
						}
					nitems[np] = "Unbind";
					npop := menumod->new(nitems);
					nres := npop.show(mainwin, p.xy, mouse);
					# the path may have gone while the menu was up
					pp2 = findpinnedpath(nspath);
					if(pp2 != nil && nres >= 0 && nres < np)
						setpathperm(pp2, perms[nres]);
					else if(pp2 != nil && nres == np)
						unbindpath(pp2);
					redrawctx();
				}
				prevbuttons = 0;
			}

		}
	ev := <-evch =>
		handleevent(ev);
		redrawctx();
	newimg := <-rsz =>
		mainwin = newimg;
		# Clamp scroll for new window size
		maxscroll := ctx_content_height - mainwin.r.dy();
		if(maxscroll < 0)
			maxscroll = 0;
		if(ctx_scroll > maxscroll)
			ctx_scroll = maxscroll;
		redrawctx();
	}
}

permitem(perm: string): string
{
	case perm {
	"ro" =>
		return "Set read-only";
	"rw" =>
		return "Set read-write (staged)";
	}
	return "Set live (written at once)";
}

visible(r: Rect): int
{
	return r.max.x > r.min.x;
}

# What a point is on, and its name (a tool's, a path's), as the zone
# was last drawn: the one place a pointer position becomes the thing
# acted on.
hit(pt: Point): (int, string)
{
	if(visible(agentnshdrrect) && agentnshdrrect.contains(pt))
		return (Hnshdr, nil);
	for(ai := 0; ai < nagentrects; ai++)
		if(agentrects[ai].contains(pt))
			return (Hagent, agentids[ai]);
	if(visible(toolsechdrrect) && toolsechdrrect.contains(pt))
		return (Htoolhdr, nil);
	if(toolsec_expanded) {
		if(visible(toolavailhdrrect) && toolavailhdrrect.contains(pt))
			return (Havailhdr, nil);
		for(i := 0; i < ntoolentryrects; i++)
			if(toolentryrects[i].contains(pt))
				return (Htool, toolentrynames[i]);
		for(i = 0; i < ntoolplusrects; i++)
			if(toolplusrects[i].contains(pt))
				return (Hplus, toolplusnames[i]);
	}
	if(agentns_expanded) {
		# the badge before the path: it is in the same row
		for(i := 0; i < nnsentryrects; i++)
			if(nsentry_badgerects != nil && i < len nsentry_badgerects &&
					visible(nsentry_badgerects[i]) && nsentry_badgerects[i].contains(pt))
				return (Hbadge, nsentrypaths[i]);
		for(i = 0; i < nnsentryrects; i++)
			if(nsentry_pathrects != nil && i < len nsentry_pathrects &&
					visible(nsentry_pathrects[i]) && nsentry_pathrects[i].contains(pt))
				return (Hpath, nsentrypaths[i]);
	}
	if(visible(usernshdrrect) && usernshdrrect.contains(pt))
		return (Huserhdr, nil);
	if(userns_expanded && visible(browserect) && browserect.contains(pt))
		return (Hbrowse, nil);
	return (Hnone, nil);
}

# The path of the agent namespace entry whose row a point is in.
nsrowat(pt: Point): string
{
	if(!agentns_expanded)
		return nil;
	for(i := 0; i < nnsentryrects; i++)
		if(nsentryrects[i].contains(pt))
			return nsentrypaths[i];
	return nil;
}

# Read the current activity's /mnt/toolctl*/event, a tick for each
# change tools9p reports.  Started again on a switch of activity; if
# tools9p is not up yet, at the next context event.
startwatch(evch: chan of string)
{
	mnt := toolctlmount();
	if(mnt == watchmount)
		return;
	if(watchpid >= 0) {
		fd := sys->open(sys->sprint("/prog/%d/ctl", watchpid), Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
		watchpid = -1;
	}
	watchmount = nil;
	fd := sys->open(mnt + "/event", Sys->OREAD);
	if(fd == nil)
		return;
	watchmount = mnt;
	pidc := chan of int;
	spawn toolwatch(evch, fd, mnt, pidc);
	watchpid = <-pidc;
}

toolwatch(evch: chan of string, fd: ref Sys->FD, mnt: string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[256] of byte;
	while(sys->read(fd, buf, len buf) > 0)
		evch <-= "tick";
	if(watchmount == mnt) {
		watchmount = nil;
		watchpid = -1;
	}
}

# The activity indicator fades over RES_ACTIVE_FADE_MS: a redraw a
# second while a resource is active or fading, and no timer otherwise.
startfade(evch: chan of string)
{
	if(fading || !anyfading())
		return;
	fading = 1;
	spawn fadetimer(evch);
}

fadetimer(evch: chan of string)
{
	while(anyfading()) {
		sys->sleep(1000);
		evch <-= "fade";
	}
	fading = 0;
}

anyfading(): int
{
	now := sys->millisec();
	for(r := resources; r != nil; r = tl r) {
		res := hd r;
		if(res.status == "active" || (res.lastused > 0 && now - res.lastused < RES_ACTIVE_FADE_MS))
			return 1;
	}
	return 0;
}

# Return the tools9p mount point for the current activity.
# Activity 0 → "/tool", activity N → "/tool.N"
updatetoolmount()
{
	if(actid_g <= 0)
		toolmount_g = "/tool";
	else
		toolmount_g = "/tool." + string actid_g;
}

toolctlmount(): string
{
	if(toolmount_g == "/tool")
		return "/mnt/toolctl";
	if(len toolmount_g > 6 && toolmount_g[0:6] == "/tool.")
		return "/mnt/toolctl." + toolmount_g[6:];
	return "/mnt/toolctl";
}

# Check if the current activity's tools9p is mounted and ready.
toolmount_ready(): int
{
	(ok, nil) := sys->stat(toolctlmount() + "/ctl");
	return ok >= 0;
}

# Re-read the active tool list from the current activity's tools9p.
# This is the ONLY source of truth for what the agent can access.
reloadtools()
{
	# MA (activity 0) displays the delegation budget, not its own tool set
	src := toolmount_g + "/tools";
	if(actid_g == 0)
		src = toolmount_g + "/budget";
	toolsraw := readfile(src);
	if(toolsraw != nil && len toolsraw > 0) {
		(nil, tl0) := sys->tokenize(toolsraw, "\n");
		activetoolset = tl0;
	} else {
		activetoolset = nil;
	}
}

handleevent(ev: string)
{
	if(hasprefix(ev, "switchactivity ")) {
		newid := strtoint(ev[len "switchactivity ":]);
		if(newid >= 0) {
			actid_g = newid;
			updatetoolmount();
			reloadtools();
			loadcontext();
			loadcatalog();
			loadpinnedpaths();
			loadmanifest();
			startwatch(evch_g);
			startfade(evch_g);
		}
		return;
	}
	if(ev == "fade")
		return;	# a redraw only
	if(ev == "catalog" || ev == "tick")
		loadcatalog();
	if(ev == "catalog")
		return;
	if(hasprefix(ev, "context") || ev == "tick") {
		# Reload tools on every tick — detects add/remove via /tool/ctl
		reloadtools();
		loadcontext();
		loadpinnedpaths();
		loadmanifest();
		loadagentname();
		startwatch(evch_g);	# if tools9p was not up before
		startfade(evch_g);
	}
	if(hasprefix(ev, "theme "))
		reloadcolors();
}

reloadcolors()
{
	lucitheme := load Lucitheme Lucitheme->PATH;
	if(lucitheme == nil)
		return;
	th := lucitheme->gettheme();
	bgcol = display_g.color(th.bg);
	accentcol = display_g.color(th.accent);
	textcol = display_g.color(th.text);
	text2col = display_g.color(th.text2);
	dimcol = display_g.color(th.dim);
	labelcol = display_g.color(th.label);
	greencol = display_g.color(th.green);
	yellowcol = display_g.color(th.yellow);
	redcol = display_g.color(th.red);
	progbgcol = display_g.color(th.progbg);
	progfgcol = display_g.color(th.progfg);
	if(menumod != nil)
		menumod->retheme(display_g);
	# The variables above are silent until something else redraws this
	# zone -- a tool list changing, an activity switch. Nothing else
	# does, on a theme switch: repaint now, with the colours just
	# reloaded (this zone, unlike a hosted app, has no tkclient ctl
	# channel for lucifer.b's "retheme" broadcast to reach).
	redrawctx();
}

# --- Drawing ---

redrawctx()
{
	if(mainwin == nil)
		return;
	mr := mainwin.r;
	if(backbuf == nil || backbuf.r.dx() != mr.dx() || backbuf.r.dy() != mr.dy() ||
			backbuf.r.min.x != mr.min.x || backbuf.r.min.y != mr.min.y)
		backbuf = display_g.newimage(mr, mainwin.chans, 0, Draw->Nofill);
	front := mainwin;
	if(backbuf != nil)
		mainwin = backbuf;
	mainwin.draw(mainwin.r, bgcol, nil, (0, 0));
	drawcontext(mainwin.r);
	if(backbuf != nil) {
		mainwin = front;
		mainwin.draw(mainwin.r, backbuf, nil, backbuf.r.min);
	}
	mainwin.flush(Draw->Flushnow);
}

drawcontext(zone: Rect)
{
	pad := 8;
	y := zone.min.y + pad - ctx_scroll;
	secgap := 12;
	# Active-tool indicator square, sized relative to the font so it stays
	# visible on Retina/mobile while remaining 10px on desktop.
	indw := mainfont.height * 3 / 4;
	if(indw < 10)
		indw = 10;
	indh := indw;
	now := sys->millisec();

	# Tap-target row heights. Section headers (which toggle expansion)
	# and NS entries (which open paths / toggle ro/rw badges) are
	# interactive — floor them at TAPMIN on mobile so every hit area
	# clears the 44pt iOS HIG minimum. Desktop pattern unchanged.
	hdrH := mainfont.height + 4;
	entryH := mainfont.height + 2;
	if(mobile) {
		if(hdrH   < TAPMIN) hdrH   = TAPMIN;
		if(entryH < TAPMIN) entryH = TAPMIN;
	}

	# Helper: test whether a row at y with given height is visible
	# Draw commands to off-screen coordinates are clipped by the image,
	# but we skip them explicitly to avoid wasted work.
	vis_top := zone.min.y;
	vis_bot := zone.max.y;

	# Reset entry rects and counters at start of each frame
	ntoolplusrects = 0;
	ntoolentryrects = 0;
	nctxentryrects = 0;
	nnsentryrects = 0;
	nagentrects = 0;
	toolavailhdrrect = Rect((0, 0), (0, 0));
	browserect = Rect((0, 0), (0, 0));
	agentnshdrrect = Rect((0, 0), (0, 0));
	usernshdrrect = Rect((0, 0), (0, 0));

	# ============================================================
	# TOP HALF: Agent's world
	# ============================================================

	# --- Why the last change was refused, until the next press ---
	if(notice != nil)
		y = drawwrapped(zone, zone.min.x + pad, y, redcol, notice) + secgap;

	# --- What the agent says it does not know (its gap tool) ---
	if(gaps != nil) {
		if(y + mainfont.height > vis_top && y < vis_bot)
			mainwin.text((zone.min.x + pad, y), labelcol, (0, 0), mainfont, "Gaps");
		y += mainfont.height + 4;
		for(gp := gaps; gp != nil; gp = tl gp) {
			gapcol := dimcol;
			case (hd gp).relevance {
			"high" =>
				gapcol = redcol;
			"medium" =>
				gapcol = yellowcol;
			}
			if(y + mainfont.height > vis_top && y < vis_bot)
				mainwin.text((zone.min.x + pad, y), gapcol, (0, 0), mainfont, "●");
			y = drawwrapped(zone, zone.min.x + pad + mainfont.width("● "), y, text2col, (hd gp).desc);
		}
		y += secgap;
	}

	# --- The agents it has made ---
	if(subagents != nil) {
		if(y + mainfont.height > vis_top && y < vis_bot)
			mainwin.text((zone.min.x + pad, y), labelcol, (0, 0), mainfont, "Agents");
		y += mainfont.height + 4;
		agentrects = array[64] of Rect;
		agentids = array[64] of string;
		for(sp := subagents; sp != nil; sp = tl sp) {
			sa := hd sp;
			texty := y + (entryH - mainfont.height) / 2;
			if(nagentrects < len agentrects) {
				agentids[nagentrects] = sa.id;
				agentrects[nagentrects++] = Rect((zone.min.x, y), (zone.max.x, y + entryH));
			}
			if(y + entryH > vis_top && y < vis_bot) {
				statecol := dimcol;
				if(sa.status == "busy" || sa.status == "late")
					statecol = accentcol;
				statex := zone.max.x - pad - mainfont.width(sa.status);
				mainwin.text((statex, texty), statecol, (0, 0), mainfont, sa.status);
				idx := zone.min.x + pad;
				name := "Agent " + sa.id;
				mainwin.text((idx, texty), text2col, (0, 0), mainfont, name);
				idx += mainfont.width(name) + 8;
				mainwin.text((idx, texty), dimcol, (0, 0), mainfont, fitpath(sa.path, statex - 8 - idx));
			}
			y += entryH;
		}
		y += secgap;
	}

	# --- Activity section (background tasks) ---
	if(bgtasks != nil) {
		if(y + mainfont.height > vis_top && y < vis_bot)
			mainwin.text((zone.min.x + pad, y), labelcol, (0, 0), mainfont, "Activity");
		y += mainfont.height + 4;

		barh := 6;
		for(bp := bgtasks; bp != nil; bp = tl bp) {
			bg := hd bp;

			blabel := bg.label;
			if(bg.status != nil && bg.status != "")
				blabel += " [" + bg.status + "]";
			if(y + mainfont.height > vis_top && y < vis_bot)
				mainwin.text((zone.min.x + pad, y), text2col, (0, 0), mainfont, blabel);
			y += mainfont.height + 2;

			if(bg.progress != nil && bg.progress != "") {
				pct := strtoint(bg.progress);
				if(pct < 0) pct = 0;
				if(pct > 100) pct = 100;
				barw := zone.dx() - 2 * pad;
				bary := y;
				if(bary + barh > vis_top && bary < vis_bot) {
					mainwin.draw(Rect(
						(zone.min.x + pad, bary),
						(zone.min.x + pad + barw, bary + barh)),
						progbgcol, nil, (0, 0));
					fillw := barw * pct / 100;
					if(fillw > 0)
						mainwin.draw(Rect(
							(zone.min.x + pad, bary),
							(zone.min.x + pad + fillw, bary + barh)),
							progfgcol, nil, (0, 0));
				}
				y += barh + 4;
			}
		}
		y += secgap;
	}

	# --- Agent Namespace section ---
	{
		nind := "▸";
		if(agentns_expanded) nind = "▾";
		hdrtexty := y + (hdrH - mainfont.height) / 2;
		if(y + hdrH > vis_top && y < vis_bot)
			mainwin.text((zone.min.x + pad, hdrtexty), textcol, (0, 0), mainfont,
				agentname + " Namespace " + nind);
		agentnshdrrect = Rect((zone.min.x, y), (zone.max.x, y + hdrH));
		y += hdrH;

		if(agentns_expanded) {
			nsentryrects = array[64] of Rect;
			nsentrypaths = array[64] of string;
			nsentry_pathrects = array[64] of Rect;
			nsentry_badgerects = array[64] of Rect;
			glyphw := mainfont.width("● ");

			for(nse := nsmanifest; nse != nil; nse = tl nse) {
				entry := hd nse;

				visible := y + entryH > vis_top && y < vis_bot;
				rowtexty := y + (entryH - mainfont.height) / 2;

				# Store full row rect for hit-testing
				if(nnsentryrects < len nsentryrects) {
					nsentryrects[nnsentryrects] = Rect(
						(zone.min.x, y), (zone.max.x, y + entryH));
					nsentrypaths[nnsentryrects] = entry.path;
				}

				# Glyph: ● mounted (green), ○ not mounted (dim)
				glyph := "●";
				gcol := greencol;
				if(!entry.mounted) {
					glyph = "○";
					gcol = dimcol;
				}
				if(visible)
					mainwin.text((zone.min.x + pad, rowtexty), gcol, (0, 0), mainfont, glyph);

				# Label
				labelx := zone.min.x + pad + glyphw;
				if(visible)
					mainwin.text((labelx, rowtexty), text2col, (0, 0), mainfont, entry.label);

				# Path (dimmer, clickable) — right of label, its end
				# where all of it would run under the badge
				labelw := mainfont.width(entry.label);
				pathx := labelx + labelw + 8;
				shown := fitpath(entry.path,
					zone.max.x - pad - mainfont.width("[" + entry.perm + "]") - 8 - pathx);
				if(visible)
					mainwin.text((pathx, rowtexty), dimcol, (0, 0), mainfont, shown);

				# Store path rect for click-to-open
				pathw := mainfont.width(shown);
				if(nnsentryrects < len nsentry_pathrects) {
					nsentry_pathrects[nnsentryrects] = Rect(
						(pathx, y), (pathx + pathw, y + entryH));
				}

				# Permission badge [ro]/[rw]/[cow] — right-aligned, clickable
				if(entry.mounted) {
					badge := "[" + entry.perm + "]";
					badgew := mainfont.width(badge);
					badgex := zone.max.x - pad - badgew;
					if(nnsentryrects < len nsentry_badgerects) {
						nsentry_badgerects[nnsentryrects] = Rect(
							(badgex, y), (badgex + badgew, y + entryH));
					}
					if(visible) {
						badgecol := dimcol;
						if(entry.perm == "rw" || entry.perm == "cow" || entry.perm == "live")
							badgecol = yellowcol;
						mainwin.text((badgex, rowtexty), badgecol, (0, 0), mainfont, badge);
					}
				}

				if(nnsentryrects < len nsentryrects)
					nnsentryrects++;

				y += entryH;

				# If not mounted, show hint on next line
				if(!entry.mounted) {
					if(y + mainfont.height > vis_top && y < vis_bot)
						mainwin.text((zone.min.x + pad + glyphw, y),
							dimcol, (0, 0), mainfont, "(not mounted)");
					y += mainfont.height + 2;
				}
			}

			# If manifest is empty, show a waiting hint
			if(nsmanifest == nil) {
				if(y + mainfont.height > vis_top && y < vis_bot)
					mainwin.text((zone.min.x + pad, y), dimcol, (0, 0),
						mainfont, "(waiting for agent)");
				y += mainfont.height + 2;
			}
		}
		y += secgap;
	}

	# --- Tools section (two-column layout) ---
	# Activity 0 lists the delegation budget, and a click there changes
	# both the budget and activity 0's own tools: the heading says so
	# (it said "Budget").
	toolseclabel := "Tools";
	if(actid_g == 0)
		toolseclabel = "Tools and budget";
	{
		ind := "▸";
		if(toolsec_expanded) ind = "▾";
		thdrtexty := y + (hdrH - mainfont.height) / 2;
		if(y + hdrH > vis_top && y < vis_bot)
			mainwin.text((zone.min.x + pad, thdrtexty), textcol, (0, 0), mainfont, toolseclabel + " " + ind);
		toolsechdrrect = Rect((zone.min.x, y), (zone.max.x, y + hdrH));
		y += hdrH;

		if(toolsec_expanded) {
			toolentryrects = array[64] of Rect;
			toolentrynames = array[64] of string;
			toolplusrects = array[64] of Rect;
			toolplusnames = array[64] of string;

			# Two-column layout: enabled on left, available on right
			zonew := zone.dx();
			colw := zonew / 2;
			lcol := zone.min.x;
			rcol := zone.min.x + colw;

			# Column headers
			if(y + mainfont.height > vis_top && y < vis_bot) {
				mainwin.text((lcol + pad, y), text2col, (0, 0), mainfont, "Active");
				mainwin.text((rcol + pad, y), text2col, (0, 0), mainfont, "Loadable");
			}
			y += mainfont.height + 2;

			# Sort active tools by lastused descending (most recently used first).
			# Tools with no resource match or lastused==0 sink to the bottom.
			drawtools := activetoolset;
			{
				ntools := 0;
				for(ct := activetoolset; ct != nil; ct = tl ct)
					ntools++;
				if(ntools > 1) {
					tnames := array[ntools] of string;
					tlast  := array[ntools] of int;
					idx := 0;
					for(ct = activetoolset; ct != nil; ct = tl ct) {
						tnames[idx] = hd ct;
						tlast[idx] = 0;
						for(rp := resources; rp != nil; rp = tl rp) {
							res := hd rp;
							if(res.rtype == "tool" &&
									(res.path == hd ct || res.label == hd ct)) {
								tlast[idx] = res.lastused;
								break;
							}
						}
						idx++;
					}
					# Insertion sort descending by lastused
					for(i := 1; i < ntools; i++) {
						tn := tnames[i];
						lval := tlast[i];
						j := i - 1;
						while(j >= 0 && tlast[j] < lval) {
							tnames[j + 1] = tnames[j];
							tlast[j + 1] = tlast[j];
							j--;
						}
						tnames[j + 1] = tn;
						tlast[j + 1] = lval;
					}
					# Rebuild list into local (do not mutate global activetoolset)
					sorted: list of string;
					for(i = ntools - 1; i >= 0; i--)
						sorted = tnames[i] :: sorted;
					drawtools = sorted;
				}
			}

			# Build available tools list (excluding active)
			availtools: list of string;
			for(kp := knowntoolnames; kp != nil; kp = tl kp) {
				kname := hd kp;
				isact := 0;
				for(ap := drawtools; ap != nil; ap = tl ap)
					if(hd ap == kname) { isact = 1; break; }
				if(!isact)
					availtools = kname :: availtools;
			}
			# Reverse to preserve order
			ravail: list of string;
			for(; availtools != nil; availtools = tl availtools)
				ravail = hd availtools :: ravail;
			availtools = ravail;

			# Render both columns in parallel, row by row
			# Mobile floors row stride at TAPMIN (44pt) so tool taps
			# don't need pixel precision (INFR-167). Desktop unchanged.
			rowH := mainfont.height + 2;
			if(mobile && rowH < TAPMIN) rowH = TAPMIN;
			tp := drawtools;
			avp := availtools;
			while(tp != nil || avp != nil) {
				visible := y + rowH > vis_top && y < vis_bot;
				texty := y + (rowH - mainfont.height) / 2;

				# Left column: enabled tool
				if(tp != nil) {
					tname := hd tp;

					# Activity indicator color
					indcol2 := dimcol;
					for(rp2 := resources; rp2 != nil; rp2 = tl rp2) {
						res2 := hd rp2;
						if(res2.rtype == "tool" &&
								(res2.path == tname || res2.label == tname)) {
							if(res2.status == "active" ||
									(res2.lastused > 0 && now - res2.lastused < RES_ACTIVE_FADE_MS))
								indcol2 = accentcol;
							else if(res2.status == "streaming")
								indcol2 = greencol;
							break;
						}
					}

					if(ntoolentryrects < len toolentryrects) {
						toolentrynames[ntoolentryrects] = tname;
						toolentryrects[ntoolentryrects++] = Rect(
							(lcol, y), (rcol, y + rowH));
					}

					if(visible) {
						tindy := y + (rowH - indh) / 2;
						mainwin.draw(Rect(
							(lcol + pad, tindy),
							(lcol + pad + indw, tindy + indh)),
							indcol2, nil, (0, 0));
						mainwin.text((lcol + pad + indw + 6, texty),
							text2col, (0, 0), mainfont, tname);
					}

					tp = tl tp;
				}

				# Right column: available tool
				if(avp != nil) {
					aname := hd avp;

					if(visible)
						mainwin.text((rcol + pad, texty), text2col, (0, 0),
							mainfont, "○ " + aname);
					if(ntoolplusrects < len toolplusrects) {
						toolplusnames[ntoolplusrects] = aname;
						toolplusrects[ntoolplusrects++] = Rect(
							(rcol, y),
							(zone.max.x, y + rowH));
					}

					avp = tl avp;
				}

				y += rowH;
			}
		}
		y += secgap;
	}

	# ============================================================
	# DIVIDER: horizontal rule separating agent world from user world
	# ============================================================
	{
		divy := y + 3;
		if(divy + 1 > vis_top && divy < vis_bot)
			mainwin.draw(Rect(
				(zone.min.x + pad, divy),
				(zone.max.x - pad, divy + 1)),
				dimcol, nil, (0, 0));
		y += 8;
	}

	# ============================================================
	# BOTTOM HALF: User's world
	# ============================================================

	# --- User Namespace section ---
	{
		uind := "▸";
		if(userns_expanded) uind = "▾";
		uhdrtexty := y + (hdrH - mainfont.height) / 2;
		if(y + hdrH > vis_top && y < vis_bot)
			mainwin.text((zone.min.x + pad, uhdrtexty), textcol, (0, 0), mainfont,
				username + " Namespace " + uind);
		usernshdrrect = Rect((zone.min.x, y), (zone.max.x, y + hdrH));
		y += hdrH;

		if(userns_expanded) {
			# Browse button — clicking opens filebrowser
			brtexty := y + (hdrH - mainfont.height) / 2;
			if(y + hdrH > vis_top && y < vis_bot) {
				mainwin.text((zone.min.x + pad, brtexty), text2col, (0, 0), mainfont,
					"Browse...");
			}
			browserect = Rect((zone.min.x, y), (zone.max.x, y + hdrH));
			y += hdrH;

			# Show pinned paths
			if(pinnedpaths != nil) {
				for(pp := pinnedpaths; pp != nil; pp = tl pp) {
					ppath := hd pp;
					if(y + mainfont.height > vis_top && y < vis_bot) {
						mainwin.text((zone.min.x + pad, y), greencol, (0, 0), mainfont,
							"● " + ppath.label);
						mainwin.text((zone.min.x + pad + mainfont.width("● " + ppath.label) + 8, y),
							dimcol, (0, 0), mainfont, ppath.srcpath);
					}
					y += mainfont.height + 2;
				}
			}
		}
	}

	if(nsmanifest == nil && bgtasks == nil && catalog == nil && activetoolset == nil &&
			gaps == nil && subagents == nil && notice == nil) {
		if(ctx_scroll == 0)
			drawcentertext(zone, "No context");
	}

	# Record total content height for scroll clamping
	ctx_content_height = y - (zone.min.y - ctx_scroll) + pad;
}

# Text at x, y in lines that end before the zone's edge, broken at
# blanks where there are any; the y after it.
drawwrapped(zone: Rect, x, y: int, col: ref Image, text: string): int
{
	w := zone.max.x - 8 - x;
	while(text != nil) {
		n := len text;
		if(mainfont.width(text) > w) {
			# the most that fits
			for(n = 1; n < len text && mainfont.width(text[0:n+1]) <= w; )
				n++;
			for(i := n; i > 0; i--)
				if(text[i] == ' ') {
					n = i;
					break;
				}
		}
		if(y + mainfont.height > zone.min.y && y < zone.max.y)
			mainwin.text((x, y), col, (0, 0), mainfont, text[0:n]);
		y += mainfont.height + 2;
		while(n < len text && text[n] == ' ')
			n++;
		text = text[n:];
	}
	return y;
}

# As much of the end of a path as fits in w: what tells two apart.
fitpath(s: string, w: int): string
{
	if(mainfont.width(s) <= w)
		return s;
	while(s != nil && mainfont.width("…" + s) > w)
		s = s[1:];
	if(s == nil)
		return nil;
	return "…" + s;
}

drawcentertext(r: Rect, text: string)
{
	tw := mainfont.width(text);
	tx := r.min.x + (r.dx() - tw) / 2;
	ty := r.min.y + (r.dy() - mainfont.height) / 2;
	mainwin.text((tx, ty), dimcol, (0, 0), mainfont, text);
}

# --- File browser ---

# The browser's row height
browlineh(): int
{
	h := mainfont.height + 2;
	if(mobile && h < TAPMIN)
		h = TAPMIN;	# 44pt finger tap target for browser entries
	return h;
}

drawbrowser(curpath, why: string, dirs, files: list of string, scroll: int)
{
	if(mainwin == nil)
		return;
	zone := mainwin.r;
	pad := 8;
	lineH := browlineh();
	y := zone.min.y + pad;

	#
	# Into the backing image, copied to the screen once at the end --
	# the same discipline redrawctx() got in bef57443 and this modal
	# was left out of. Clearing the zone and repainting straight into
	# the window is invisible on a hosted display behind a compositor
	# and a full-panel flicker on a framebuffer that IS the screen.
	#
	if(backbuf == nil || backbuf.r.dx() != zone.dx() || backbuf.r.dy() != zone.dy() ||
			backbuf.r.min.x != zone.min.x || backbuf.r.min.y != zone.min.y)
		backbuf = display_g.newimage(zone, mainwin.chans, 0, Draw->Nofill);
	front := mainwin;
	if(backbuf != nil)
		mainwin = backbuf;

	mainwin.draw(zone, bgcol, nil, (0, 0));

	# Header row: ↑  <path>  Bind ✕
	# Reliable Unicode glyphs (the bundled unicode.sans font has no Nerd
	# Font / Private-Use-Area coverage, so the old codicons U+EAA1/EB15/EA76
	# rendered as missing-glyph boxes). \u25B2 up, \u2715 close; "Bind" stays text
	# (no chain-link glyph exists in this font's coverage).
	upicon   := "\u25B2";		# \u25B2
	bindlbl  := "Bind";
	closeicon := "\u2715";		# \u2715
	backw   := mainfont.width(upicon);
	cancelw := mainfont.width(closeicon);
	bindw   := mainfont.width(bindlbl);

	# Mobile floors for the three header tap targets. The close glyph
	# is a DESTRUCTIVE action so its rect must be (a) at least TAPMIN
	# wide on its own, and (b) separated from the adjacent non-destructive
	# Bind by a generous gap so a thumb that lands slightly off Bind
	# can't close the browser by accident.
	xhitw := cancelw;
	bindhitw := bindw;
	backhitw := backw;
	destructive_gap := 8;
	if(mobile) {
		if(xhitw < TAPMIN)    xhitw    = TAPMIN;
		if(bindhitw < TAPMIN) bindhitw = TAPMIN;
		if(backhitw < TAPMIN) backhitw = TAPMIN;
		destructive_gap = TAPMIN;	# ~44pt clear buffer
	}

	# Vertical baseline for header text — center inside lineH so taller
	# tap rects don't leave the labels top-aligned in an empty strip.
	htexty := y + (lineH - mainfont.height) / 2;

	brow_backrect = Rect((zone.min.x + pad, y),
		(zone.min.x + pad + backhitw, y + lineH));
	upcol := accentcol;
	if(curpath == "/")
		upcol = dimcol;
	mainwin.text((zone.min.x + pad, htexty), upcol, (0, 0), mainfont, upicon);

	# Path — truncate at / boundary from left if too wide
	pathx   := zone.min.x + pad + backhitw + 6;
	pathend := zone.max.x - pad - xhitw - destructive_gap - bindhitw - 4;
	maxpathw := pathend - pathx;
	disp    := curpath;
	if(mainfont.width(disp) > maxpathw) {
		# Trim at "/" boundaries, prepend ellipsis
		for(i := 1; i < len disp; i++) {
			if(disp[i] == '/') {
				candidate := "\u2026" + disp[i:];
				if(mainfont.width(candidate) <= maxpathw) {
					disp = candidate;
					break;
				}
			}
		}
		# Fallback: character-level trim if no / boundary fits
		if(mainfont.width(disp) > maxpathw) {
			while(len disp > 1 && mainfont.width("\u2026" + disp[1:]) > maxpathw)
				disp = disp[1:];
			disp = "\u2026" + disp[1:];
		}
	}
	mainwin.text((pathx, htexty), text2col, (0, 0), mainfont, disp);

	# X (destructive) anchored to the right edge; Bind sits to the left
	# with destructive_gap between them. Glyph and label centered inside
	# their (mobile-floored) tap rects.
	x_left  := zone.max.x - pad - xhitw;
	x_right := zone.max.x - pad;
	brow_cancelrect = Rect((x_left, y), (x_right, y + lineH));
	x_glyph_x := x_left + (xhitw - cancelw) / 2;
	mainwin.text((x_glyph_x, htexty), redcol, (0, 0), mainfont, closeicon);

	bind_right := x_left - destructive_gap;
	bind_left  := bind_right - bindhitw;
	brow_bindrect = Rect((bind_left, y), (bind_right, y + lineH));
	bind_label_x := bind_left + (bindhitw - bindw) / 2;
	mainwin.text((bind_label_x, htexty), greencol, (0, 0), mainfont, bindlbl);

	y += lineH + 2;
	mainwin.draw(Rect((zone.min.x + pad, y), (zone.max.x - pad, y + 1)), dimcol, nil, (0, 0));
	y += 4;

	# --- Multi-column grid layout (Navigator style) ---
	#
	# Calculate separate column widths for dirs and files, then pack
	# as many columns as fit in the zone.  scroll counts in rows.

	usablew := zone.dx() - 2 * pad;

	# Empty directory feedback
	if(dirs == nil && files == nil) {
		mainwin.text((zone.min.x + pad, y), dimcol, (0, 0), mainfont, why);
		brow_ndirs  = 0;
		brow_nfiles = 0;
		brow_maxscroll = 0;
		# (it returned with mainwin still the backing image: nothing
		# drawn after was ever on the screen)
		if(backbuf != nil) {
			mainwin = front;
			mainwin.draw(zone, backbuf, nil, backbuf.r.min);
		}
		mainwin.flush(Draw->Flushnow);
		return;
	}

	# Separate column widths for dirs and files
	maxdirw := 40;
	for(dw := dirs; dw != nil; dw = tl dw) {
		w := mainfont.width(hd dw + "/");
		if(w > maxdirw) maxdirw = w;
	}
	maxfilew := 40;
	for(fw := files; fw != nil; fw = tl fw) {
		w := mainfont.width(hd fw);
		if(w > maxfilew) maxfilew = w;
	}
	dircolw  := maxdirw + 14;	# entry + inter-column gap
	filecolw := maxfilew + 14;
	dirncols := usablew / dircolw;
	if(dirncols < 1) dirncols = 1;
	if(dirncols > 6) dirncols = 6;
	filencols := usablew / filecolw;
	if(filencols < 1) filencols = 1;
	if(filencols > 6) filencols = 6;

	# Compute total rows for scroll bounds.
	# Dirs and files are separate sections, each with their own column count.
	ndir := 0;
	for(dc := dirs; dc != nil; dc = tl dc)
		ndir++;
	nfile := 0;
	for(fc := files; fc != nil; fc = tl fc)
		nfile++;
	dirrows := (ndir + dirncols - 1) / dirncols;
	if(ndir == 0) dirrows = 0;
	filerows := (nfile + filencols - 1) / filencols;
	if(nfile == 0) filerows = 0;
	# separator row counts as 1 row if both sections exist
	seprows := 0;
	if(nfile > 0 && ndir > 0)
		seprows = 1;
	totalrows := dirrows + seprows + filerows;
	# visible rows in the zone below the header
	visH := zone.max.y - pad - y;
	visrows := visH / lineH;
	if(visrows < 1) visrows = 1;
	brow_maxscroll = totalrows - visrows;
	if(brow_maxscroll < 0) brow_maxscroll = 0;

	skip := scroll;	# rows to skip due to scroll

	if(brow_dirrects == nil) {
		brow_dirrects = array[512] of Rect;
		brow_dirnames = array[512] of string;
		brow_filerects = array[512] of Rect;
		brow_filenames = array[512] of string;
	}
	brow_ndirs  = 0;
	brow_nfiles = 0;

	# Layout state for visible entries
	vcol  := 0;	# column within current visible row
	vcur  := y;	# y of current visible row
	rownum := 0;	# logical row number (for scroll skip)

	# Draw directories
	for(dl := dirs; dl != nil; dl = tl dl) {
		if(rownum >= skip) {
			cx := zone.min.x + pad + vcol * dircolw;
			if(vcur + lineH <= zone.max.y - pad) {
				if(brow_ndirs < len brow_dirrects) {
					brow_dirrects[brow_ndirs] = Rect(
						(cx, vcur), (cx + dircolw, vcur + lineH));
					brow_dirnames[brow_ndirs] = hd dl;
					brow_ndirs++;
				}
				mainwin.text((cx, vcur), textcol, (0, 0), mainfont, hd dl + "/");
			}
		}
		vcol++;
		if(vcol >= dirncols) {
			vcol = 0;
			if(rownum >= skip)
				vcur += lineH;
			rownum++;
		}
	}
	# Finish partial last row of dirs
	if(vcol != 0) {
		vcol = 0;
		if(rownum >= skip)
			vcur += lineH;
		rownum++;
	}

	# Separator between dirs and files
	if(files != nil && ndir > 0) {
		if(rownum >= skip) {
			if(vcur + 3 < zone.max.y - pad)
				mainwin.draw(Rect((zone.min.x + pad, vcur + 2),
					(zone.max.x - pad, vcur + 3)), dimcol, nil, (0, 0));
			vcur += 6;
		}
		rownum++;
	}

	# Draw files
	if(files != nil) {
		for(fl := files; fl != nil; fl = tl fl) {
			if(rownum >= skip) {
				cx := zone.min.x + pad + vcol * filecolw;
				if(vcur + lineH <= zone.max.y - pad) {
					if(brow_nfiles < len brow_filerects) {
						brow_filerects[brow_nfiles] = Rect(
							(cx, vcur), (cx + filecolw, vcur + lineH));
						brow_filenames[brow_nfiles] = hd fl;
						brow_nfiles++;
					}
					mainwin.text((cx, vcur), textcol, (0, 0), mainfont, hd fl);
				}
			}
			vcol++;
			if(vcol >= filencols) {
				vcol = 0;
				if(rownum >= skip)
					vcur += lineH;
				rownum++;
			}
		}
	}

	if(backbuf != nil) {
		mainwin = front;
		mainwin.draw(zone, backbuf, nil, backbuf.r.min);
	}
	mainwin.flush(Draw->Flushnow);
}

filebrowser(startpath: string): string
{
	curpath := startpath;
	if(curpath == nil || curpath == "")
		curpath = "/";

	scroll := 0;
	result := "";
	prevbut := 0;
	press: Point;		# where button 1 went down
	draglasty := 0;
	dragacc := 0;		# pixels dragged not yet a row
	dragging := 0;

	#
	# The directory is read when the path changes and the view is
	# drawn when something changed -- NOT once per mouse event. This
	# loop used to read the directory and repaint the whole zone on
	# every pointer motion; on a card filesystem behind a framebuffer
	# that is the screen, that was a directory read plus a full
	# clear-and-repaint dozens of times a second under the cursor:
	# profuse flicker, and clicks lost behind the backlog.
	#
	dirs: list of string;
	files: list of string;
	readpath := "";
	why := "";		# why nothing is listed
	needdraw := 1;

	for(;;) {
		if(readpath != curpath) {
			dirs = nil;
			files = nil;
			why = "empty";
			fd := sys->open(curpath, Sys->OREAD);
			if(fd == nil)
				why = sys->sprint("%r");
			else {
				for(;;) {
					(n, ds) := sys->dirread(fd);
					if(n < 0)
						why = sys->sprint("%r");
					if(n <= 0)
						break;
					for(di := 0; di < len ds; di++) {
						if(ds[di].mode & Sys->DMDIR)
							dirs = ds[di].name :: dirs;
						else
							files = ds[di].name :: files;
					}
				}
			}
			dirs = sortstrlist(dirs);
			files = sortstrlist(files);
			readpath = curpath;
			needdraw = 1;
		}

		# Draw browser UI (populates brow_* module-level arrays)
		if(needdraw) {
			drawbrowser(curpath, why, dirs, files, scroll);
			needdraw = 0;
		}

		# Wait for mouse event, zone resize, or context event.
		# INFR-28: also handle ctx events here so theme switches that
		# happen while the file browser is open update the browser's
		# colours.  Previously this modal ignored evch_g entirely and
		# the browser stayed frozen on the theme that was active when
		# it opened — visible especially when the base context view
		# (which DID retheme) sat behind a stuck browser overlay.
		p: ref Pointer;
		alt {
		p = <-mousech_g =>
			;
		newimg := <-rszch_g =>
			mainwin = newimg;
			if(mainwin == nil) {
				result = nil;
				break;
			}
			needdraw = 1;
			continue;
		ev := <-evch_g =>
			handleevent(ev);
			needdraw = 1;
			continue;	# loop redraws browser with refreshed colours
		}
		if(p == nil)
			continue;
		wasdown2 := prevbut;
		prevbut = p.buttons;

		# Mouse wheel scroll
		if(p.buttons & 8) {
			if(scroll > 0) { scroll--; needdraw = 1; }
			continue;
		}
		if(p.buttons & 16) {
			if(scroll < brow_maxscroll) { scroll++; needdraw = 1; }
			continue;
		}

		# Button-3: cancel.  Not a finger held still (button 1 up as
		# button 3 comes down): a finger resting before it drags
		# would close the browser under it.
		if((p.buttons & 4) != 0 && (wasdown2 & 4) == 0) {
			if(wasdown2 & 1) {
				dragging = 0;
				continue;
			}
			result = nil;
			break;
		}

		#
		# A finger scrolls by dragging, as the context view below it
		# does: a touch screen has no wheel, and this view acted on
		# every press, so a directory longer than the zone (/dis/wm on
		# the Pi's panel) could never be scrolled and what was past its
		# end could never be reached.  So button 1 decides at release:
		# a press that moved less than Dragmin is a tap, taken at
		# where it was pressed; one that moved more scrolled the rows
		# under it, a row for each row's height dragged, and does
		# nothing else.
		#
		if((p.buttons & 1) && !(wasdown2 & 1)) {
			press = p.xy;
			draglasty = p.xy.y;
			dragacc = 0;
			dragging = 0;
			continue;
		}
		if((p.buttons & 1) && (wasdown2 & 1)) {
			if(!dragging) {
				dy := p.xy.y - press.y;
				if(dy < 0)
					dy = -dy;
				if(dy > Dragmin)
					dragging = 1;
			}
			if(dragging) {
				# drag up (y falls): the rows move up, later ones show
				dragacc += draglasty - p.xy.y;
				draglasty = p.xy.y;
				rowh := browlineh();
				was := scroll;
				while(dragacc >= rowh) {
					dragacc -= rowh;
					if(scroll < brow_maxscroll)
						scroll++;
				}
				while(dragacc <= -rowh) {
					dragacc += rowh;
					if(scroll > 0)
						scroll--;
				}
				if(scroll != was)
					needdraw = 1;
			}
			continue;
		}

		# Button 1 released: a tap, unless it dragged (button 3 coming
		# down as it goes up, a finger held still, was passed over above)
		if(!(p.buttons & 1) && (wasdown2 & 1)) {
			if(dragging) {
				dragging = 0;
				continue;
			}
			p = ref Pointer(p.buttons, press, p.msec);
			# Cancel button
			if(brow_cancelrect.max.x > brow_cancelrect.min.x &&
					brow_cancelrect.contains(p.xy)) {
				result = nil;
				break;
			}
			# Back ([<]) button
			if(brow_backrect.max.x > brow_backrect.min.x &&
					brow_backrect.contains(p.xy)) {
				parent := pathparent(curpath);
				if(parent != curpath) {
					curpath = parent;
					scroll = 0;
				}
				continue;
			}
			# Bind current directory
			if(brow_bindrect.max.x > brow_bindrect.min.x &&
					brow_bindrect.contains(p.xy)) {
				result = curpath;
				break;
			}
			# Directory entry: navigate into it
			clicked := 0;
			for(di2 := 0; di2 < brow_ndirs; di2++) {
				if(brow_dirrects[di2].contains(p.xy)) {
					if(curpath == "/")
						curpath = "/" + brow_dirnames[di2];
					else
						curpath = curpath + "/" + brow_dirnames[di2];
					scroll = 0;
					clicked = 1;
					break;
				}
			}
			if(clicked)
				continue;
			# File entry click: launch .dis apps or open in edit
			for(fi := 0; fi < brow_nfiles; fi++) {
				if(brow_filerects[fi].contains(p.xy)) {
					fpath: string;
					if(curpath == "/")
						fpath = "/" + brow_filenames[fi];
					else
						fpath = curpath + "/" + brow_filenames[fi];
					if(islaunchabledis(fpath))
						launchdisapp(fpath);
					else if(len fpath > 4 && fpath[len fpath - 4:] == ".dis")
						sys->fprint(sys->fildes(2), "lucictx: skipping non-launchable .dis: %s\n", fpath);
					else if(!plumbopenfile(fpath, curpath)) {
						# No plumber — fall back to opening in the editor.
						openineditor(fpath);
					}
					break;
				}
			}
		}
	}

	return result;
}

# --- Namespace loading ---

loadcontext()
{
	# Resources
	resources = nil;
	base := sys->sprint("%s/activity/%d/context/resources", mountpt_g, actid_g);
	for(i := 0; ; i++) {
		s := readfile(sys->sprint("%s/%d", base, i));
		if(s == nil)
			break;
		s = strip(s);
		attrs := parseattrs(s);
		lu := 0;
		lus := getattr(attrs, "lastused");
		if(lus != nil) {
			lu = strtoint(lus);
			if(lu < 0) lu = 0;
		}
		resources = ref Resource(
			getattr(attrs, "path"),
			getattr(attrs, "label"),
			getattr(attrs, "type"),
			getattr(attrs, "status"),
			getattr(attrs, "via"),
			lu
		) :: resources;
	}
	resources = revres(resources);

	# Gaps
	gaps = nil;
	base = sys->sprint("%s/activity/%d/context/gaps", mountpt_g, actid_g);
	for(i = 0; ; i++) {
		s := readfile(sys->sprint("%s/%d", base, i));
		if(s == nil)
			break;
		s = strip(s);
		attrs := parseattrs(s);
		gaps = ref Gap(
			getattr(attrs, "desc"),
			getattr(attrs, "relevance")
		) :: gaps;
	}
	gaps = revgaps(gaps);

	# Background tasks
	bgtasks = nil;
	base = sys->sprint("%s/activity/%d/context/background", mountpt_g, actid_g);
	for(i = 0; ; i++) {
		s := readfile(sys->sprint("%s/%d", base, i));
		if(s == nil)
			break;
		s = strip(s);
		attrs := parseattrs(s);
		bgtasks = ref BgTask(
			getattr(attrs, "label"),
			getattr(attrs, "status"),
			getattr(attrs, "progress")
		) :: bgtasks;
	}
	bgtasks = revbg(bgtasks);

	loadsubagents();
	loadcatalog();
}

loadsubagents()
{
	subagents = nil;
	(nil, lines) := sys->tokenize(readfile(toolctlmount() + "/agents/ctl"), "\n");
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " ");
		if(n < 2)
			continue;
		# one made here has the name it is posted under in #s
		path := "";
		if(tl tl f != nil && hasprefix(hd tl tl f, "/"))
			path = hd tl tl f;
		subagents = ref Subagent(hd f, hd tl f, path) :: subagents;
	}
	r: list of ref Subagent;
	for(; subagents != nil; subagents = tl subagents)
		r = hd subagents :: r;
	subagents = r;
}

loadagentname()
{
	s := readfile("/tmp/veltro/.ns/agentname");
	if(s != nil && s != "")
		agentname = strip(s);
	else
		agentname = "Agent";
}

loadmanifest()
{
	nsmanifest = nil;
	# Each activity's tools9p writes its own manifest file.
	# Activity 0 → /tmp/veltro/.ns/manifest
	# Activity N → /tmp/veltro/.ns/manifest.N
	mpath := "/tmp/veltro/.ns/manifest";
	if(actid_g > 0)
		mpath = "/tmp/veltro/.ns/manifest." + string actid_g;
	raw := readfile(mpath);
	if(raw == nil)
		return;
	(nil, lines) := sys->tokenize(raw, "\n");
	for(; lines != nil; lines = tl lines) {
		line := hd lines;
		attrs := parseattrs(line);
		path := getattr(attrs, "path");
		if(path == nil || path == "")
			continue;
		label := getattr(attrs, "label");
		if(label == nil) label = path;
		perm := getattr(attrs, "perm");
		if(perm == nil) perm = "ro";
		# Manifest entries are generated from INSIDE the restricted namespace
		# (emitmanifest runs after FORKNS + restrictns). If a path is in the
		# manifest, it IS accessible to the agent's tools. Always show mounted.
		nsmanifest = ref NsEntry(path, label, perm, 1) :: nsmanifest;
	}
	# Append pinned paths (user-bound via Browse) as agent NS entries.
	# These are paths the agent gains access to via /tool/paths → lucibridge.
	# If a pinned path already appears in the manifest (from -p at startup),
	# override its perm with the authoritative value from /tool/paths.
	for(pp := pinnedpaths; pp != nil; pp = tl pp) {
		p := hd pp;
		# Check if already in manifest (e.g. from -p flag at startup)
		existing: ref NsEntry;
		for(chk := nsmanifest; chk != nil; chk = tl chk)
			if((hd chk).path == p.srcpath) { existing = hd chk; break; }
		if(existing != nil) {
			# Override perm from /tool/paths (authoritative)
			existing.perm = p.perm;
			continue;
		}
		mounted := 0;
		(ok2, nil) := sys->stat(p.srcpath);
		if(ok2 >= 0)
			mounted = 1;
		nsmanifest = ref NsEntry(p.srcpath, p.label, p.perm, mounted) :: nsmanifest;
	}

	# Reverse to preserve manifest order (pinned paths appear at end)
	rev: list of ref NsEntry;
	for(q := nsmanifest; q != nil; q = tl q)
		rev = hd q :: rev;
	nsmanifest = rev;
}

loadcatalog()
{
	catalog = nil;
	for(i := 0; ; i++) {
		s := readfile(sys->sprint("%s/catalog/%d", mountpt_g, i));
		if(s == nil)
			break;
		s = strip(s);
		attrs := parseattrs(s);
		mntpath := getattr(attrs, "mntpath");
		if(mntpath == nil) mntpath = "";
		dial := getattr(attrs, "mount");
		if(dial == nil) dial = "";
		catalog = ref CatalogEntry(
			safeattrtext(getattr(attrs, "name")),
			getattr(attrs, "desc"),
			getattr(attrs, "type"),
			mntpath,
			dial
		) :: catalog;
	}
	catalog = revcat(catalog);
}

# --- Resource mounting ---

safeattrtext(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '=')
			out[len out] = ':';
		else if(c == '\n' || c == '\r' || c == '\t')
			out[len out] = ' ';
		else
			out[len out] = c;
	}
	i = 0;
	while(i < len out && out[i] == ' ')
		i++;
	j := len out;
	while(j > i && out[j-1] == ' ')
		j--;
	if(i >= j)
		return "";
	return out[i:j];
}

pathbase(s: string): string
{
	if(s == nil || s == "")
		return "";
	# Remove trailing slashes
	while(len s > 1 && s[len s - 1] == '/')
		s = s[0:len s - 1];
	# Find last /
	i := len s - 1;
	while(i > 0 && s[i] != '/')
		i--;
	if(s[i] == '/')
		return s[i + 1:];
	return s;
}

pathparent(s: string): string
{
	if(s == nil || s == "" || s == "/")
		return "/";
	# Remove trailing slashes
	while(len s > 1 && s[len s - 1] == '/')
		s = s[0:len s - 1];
	i := len s - 1;
	while(i > 0 && s[i] != '/')
		i--;
	if(i == 0)
		return "/";
	return s[0:i];
}

scantoolcatalog(): list of string
{
	fd := sys->open("/dis/veltro/tools", Sys->OREAD);
	if(fd == nil)
		return nil;
	result: list of string;
	for(;;) {
		(n, ds) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < len ds; i++) {
			nm := ds[i].name;
			if(len nm > 4 && nm[len nm - 4:] == ".dis")
				result = nm[0:len nm - 4] :: result;
		}
	}
	return sortstrlist(result);
}

sortstrlist(l: list of string): list of string
{
	n := 0;
	for(p := l; p != nil; p = tl p)
		n++;
	if(n == 0)
		return nil;
	a := array[n] of string;
	i := 0;
	for(p = l; p != nil; p = tl p)
		a[i++] = hd p;
	# Insertion sort
	for(i = 1; i < n; i++) {
		v := a[i];
		j := i - 1;
		while(j >= 0 && a[j] > v) {
			a[j + 1] = a[j];
			j--;
		}
		a[j + 1] = v;
	}
	result: list of string;
	for(i = n - 1; i >= 0; i--)
		result = a[i] :: result;
	return result;
}

addtool(name: string)
{
	# Guard: skip if already active
	for(tp := activetoolset; tp != nil; tp = tl tp)
		if(hd tp == name)
			return;
	if(!toolmount_ready())
		return;
	# What follows an add is done only if tools9p took it: refused, the
	# tool was still put in the budget, or shown as a resource.
	if(ctlwrite(toolctlmount() + "/ctl", "add " + name)) {
		if(actid_g == 0) {
			# MA: also add to delegation budget so child tasks can use it
			ctlwrite(toolctlmount() + "/ctl", "budget-add " + name);
		} else {
			writetofile(sys->sprint("%s/activity/%d/context/ctl", mountpt_g, actid_g),
				"resource add path=" + name + " label=" + name + " type=tool status=idle");
		}
	}
	# Re-read from tools9p to confirm the change took effect
	reloadtools();
	loadcontext();
	redrawctx();
}

removetool(name: string)
{
	if(!toolmount_ready())
		return;
	removed := ctlwrite(toolctlmount() + "/ctl", "remove " + name);
	if(actid_g == 0) {
		# MA: also remove from delegation budget (a tool that is in
		# the budget and not among its own is removed from the budget)
		# -- its own refusing is then no refusal
		if(ctlwrite(toolctlmount() + "/ctl", "budget-remove " + name))
			notice = nil;
	} else if(removed) {
		writetofile(sys->sprint("%s/activity/%d/context/ctl", mountpt_g, actid_g), "resource remove " + name);
	}
	# Re-read from tools9p to confirm the change took effect
	reloadtools();
	loadcontext();
	redrawctx();
}

openpath(path: string)
{
	if(path == nil || path == "")
		return;
	(ok, dir) := sys->stat(path);
	if(ok < 0) {
		sys->fprint(sys->fildes(2), "lucictx: openpath stat failed: %s: %r\n", path);
		return;
	}
	if(dir.mode & Sys->DMDIR) {
		# Directory: open file browser at this path
		fpath := filebrowser(path);
		if(fpath != nil && fpath != "")
			bindpath(fpath);
		redrawctx();
	} else if(islaunchabledis(path)) {
		# Launchable .dis app: run in presentation zone
		launchdisapp(path);
	} else if(len path > 4 && path[len path - 4:] == ".dis") {
		# Non-launchable .dis bytecode: skip (not useful in editor)
		sys->fprint(sys->fildes(2), "lucictx: skipping non-launchable .dis: %s\n", path);
	} else {
		# File: open in edit (ensure it's running first)
		openineditor(path);
	}
}

# Allowed dis path prefixes for GUI app launch from context zone.
# Must match the whitelist in lucifer.b.
ALLOWED_DIS_PREFIXES: con "/dis/wm/:/dis/xenith/";

# Check if path is a launchable .dis app.  Keep this in step with lucifer.b's
# validdispath(), which is the execution gate for presentation app loads.
islaunchabledis(path: string): int
{
	if(path == nil || len path == 0)
		return 0;
	# Check allowed prefixes
	prefixes := "/dis/wm/" :: "/dis/xenith/" :: nil;
	ok := 0;
	for(pl := prefixes; pl != nil; pl = tl pl) {
		pfx := hd pl;
		if(len path >= len pfx && path[0:len pfx] == pfx) {
			ok = 1;
			break;
		}
	}
	if(!ok)
		return 0;
	if(len path < 4 || path[len path - 4:] != ".dis")
		return 0;
	for(i := 0; i < len path; i++) {
		c := path[i];
		if(c <= ' ' || c == 16r7F)
			return 0;
	}
	for(i = 0; i < len path - 1; i++) {
		if(path[i] == '.' && path[i + 1] == '.')
			return 0;
		if(path[i] == '/' && path[i + 1] == '/')
			return 0;
		if(path[i] == '/' && path[i + 1] == '.' &&
				(i + 2 >= len path || path[i + 2] == '/'))
			return 0;
	}
	return 1;
}

# Launch a .dis app into the presentation zone.
# Derives a short id from the filename (e.g. "/dis/wm/clock.dis" -> "clock").
launchdisapp(path: string)
{
	# Extract app name from path for artifact id
	name := path;
	for(i := len path - 1; i >= 0; i--) {
		if(path[i] == '/') {
			name = path[i+1:];
			break;
		}
	}
	# Strip .dis suffix
	if(len name > 4 && name[len name - 4:] == ".dis")
		name = name[0:len name - 4];

	pctl := sys->sprint("%s/activity/%d/presentation/ctl", mountpt_g, actid_g);
	cmd := sys->sprint("create id=%s type=app label=%s dis=%s", name, name, path);
	writetofile(pctl, cmd);
	writetofile(pctl, "center id=" + name);
}

# Plumb a file-open so the plumber routes it to the presentation view by
# type (pdf/image/markdown -> content, text/source -> editor) — the same
# shared path ftree uses.  Returns 1 if the plumber accepted it, 0 if none
# is running (caller falls back to opening in the editor directly).
plumbopenfile(path, dir: string): int
{
	if(plumbmod == nil) {
		plumbmod = load Plumbmsg Plumbmsg->PATH;
		# init(1, nil, 0) opens the send fd; init(0, nil, 0) returns without
		# one, so send() would fail "fd out of range".
		if(plumbmod != nil && plumbmod->init(1, nil, 0) < 0)
			plumbmod = nil;
	}
	if(plumbmod == nil)
		return 0;
	msg := ref Plumbmsg->Msg("lucictx", nil, dir, "text", "", array of byte path);
	if(msg.send() < 0)
		return 0;
	return 1;
}

# Open path in the editor: through its posted server (#seditor/fs,
# post9p(2)) when one runs, mounted in a name space of the proc's own;
# else start one on the file.  Nothing waits for it to appear.
openineditor(path: string)
{
	done := chan of int;
	spawn editoropen(path, done);
	if(<-done)
		return;
	pctl := sys->sprint("%s/activity/%d/presentation/ctl", mountpt_g, actid_g);
	writetofile(pctl, "create id=editor type=app dis=/dis/wm/editor.dis label=editor data=" + path);
	writetofile(pctl, "center id=editor");
}

editoropen(path: string, done: chan of int)
{
	sys->pctl(Sys->FORKNS, nil);
	fd := sys->open("#seditor/fs", Sys->ORDWR);
	if(fd == nil || sys->mount(fd, nil, "/mnt/editor", Sys->MREPL, nil) < 0) {
		done <-= 0;
		return;
	}
	done <-= writetofile("/mnt/editor/ctl", "open " + path) > 0;
}

# Find a PinnedPath matching the given source path, or nil if not found.
findpinnedpath(path: string): ref PinnedPath
{
	for(pp := pinnedpaths; pp != nil; pp = tl pp)
		if((hd pp).srcpath == path)
			return hd pp;
	return nil;
}

bindpath(srcpath: string)
{
	if(!toolmount_ready())
		return;
	# Register in tools9p; lucibridge reads /tool/paths and binds in its namespace.
	if(!ctlwrite(toolctlmount() + "/ctl", "bindpath " + srcpath))
		return;
	loadpinnedpaths();
	loadmanifest();
	loadcontext();
	redrawctx();
}

unbindpath(pp: ref PinnedPath)
{
	if(pp == nil)
		return;
	if(!ctlwrite(toolctlmount() + "/ctl", "unbindpath " + pp.srcpath))
		return;
	loadpinnedpaths();
	loadmanifest();
	loadcontext();
	redrawctx();
}

# Give a pinned path another permission: ro, rw (staged) or live.
setpathperm(pp: ref PinnedPath, perm: string)
{
	if(ctlwrite(toolctlmount() + "/ctl", "setperm " + pp.srcpath + " " + perm)) {
		loadpinnedpaths();
		loadmanifest();
		loadcontext();
	}
	redrawctx();
}

# Rebuild pinnedpaths from tools9p /paths (authoritative source).
# Format: "path perm" per line (e.g. "/n/local/Users/pdfinn/tmp rw").
loadpinnedpaths()
{
	raw := readfile(toolmount_g + "/paths");
	(nil, ptl) := sys->tokenize(raw, "\n");
	pinnedpaths = nil;
	for(p := ptl; p != nil; p = tl p) {
		line := hd p;
		if(line == "")
			continue;
		# Parse "path perm" — default perm is "rw" for backward compat
		(src, perm) := splitpathperm(line);
		# the scratch is tools9p's own and in the manifest: no pin of the user's
		if(src == "" || perm == "cow")
			continue;
		base := pathbase(src);
		if(base == nil || base == "")
			base = "path";
		pinnedpaths = ref PinnedPath(base, src, "", perm) :: pinnedpaths;
	}
	# Reverse to match tools9p order (tools9p prepends, so list is reversed)
	rev: list of ref PinnedPath;
	for(q := pinnedpaths; q != nil; q = tl q)
		rev = hd q :: rev;
	pinnedpaths = rev;
}

# Split "path [perm]" into (path, perm). Default perm is "rw".
splitpathperm(s: string): (string, string)
{
	for(i := len s - 1; i > 0; i--) {
		if(s[i] == ' ') {
			tail := s[i+1:];
			if(tail == "ro" || tail == "rw" || tail == "live" || tail == "cow")
				return (s[0:i], tail);
			break;
		}
	}
	return (s, "rw");
}

# --- Attribute parsing ---

parseattrs(s: string): list of ref Attr
{
	kstarts := array[32] of int;
	eqposs := array[32] of int;
	nkp := 0;

	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;

	j := i;
	while(j < len s) {
		if(s[j] == '=') {
			kstart := j - 1;
			while(kstart > i && s[kstart - 1] != ' ' && s[kstart - 1] != '\t')
				kstart--;
			if(kstart >= 0 && kstart < j) {
				if(kstart == 0 || kstart == i || s[kstart - 1] == ' ' || s[kstart - 1] == '\t') {
					if(nkp >= len kstarts) {
						nks := array[len kstarts * 2] of int;
						nks[0:] = kstarts[0:nkp];
						kstarts = nks;
						neq := array[len eqposs * 2] of int;
						neq[0:] = eqposs[0:nkp];
						eqposs = neq;
					}
					kstarts[nkp] = kstart;
					eqposs[nkp] = j;
					nkp++;
				}
			}
		}
		j++;
	}

	attrs: list of ref Attr;
	for(k := 0; k < nkp; k++) {
		key := s[kstarts[k]:eqposs[k]];
		vstart := eqposs[k] + 1;
		vend: int;
		if(key != "text" && key != "data" && k + 1 < nkp) {
			vend = kstarts[k + 1];
			while(vend > vstart && (s[vend - 1] == ' ' || s[vend - 1] == '\t'))
				vend--;
		} else
			vend = len s;
		val := "";
		if(vstart < vend)
			val = s[vstart:vend];
		attrs = ref Attr(key, val) :: attrs;
		if(key == "text" || key == "data")
			break;
	}

	rev: list of ref Attr;
	for(; attrs != nil; attrs = tl attrs)
		rev = hd attrs :: rev;
	return rev;
}

getattr(attrs: list of ref Attr, key: string): string
{
	for(; attrs != nil; attrs = tl attrs)
		if((hd attrs).key == key)
			return (hd attrs).val;
	return nil;
}

# --- File I/O helpers ---

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	result := "";
	buf := array[8192] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		result += string buf[0:n];
	}
	if(result == "")
		return nil;
	return result;
}

# A request to a control file: 1 if it was taken whole.  If not, why
# is shown at the top of the zone.
ctlwrite(path: string, text: string): int
{
	fd := sys->open(path, Sys->OWRITE);
	b := array of byte text;
	if(fd != nil && sys->write(fd, b, len b) == len b)
		return 1;
	notice = sys->sprint("%s: %r", text);
	sys->fprint(sys->fildes(2), "lucictx: %s\n", notice);
	return 0;
}

writetofile(path: string, text: string): int
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil) {
		sys->fprint(sys->fildes(2), "lucictx: writetofile open failed: %s: %r\n", path);
		return -1;
	}
	b := array of byte text;
	n := sys->write(fd, b, len b);
	if(n != len b)
		sys->fprint(sys->fildes(2), "lucictx: writetofile short write: %s: wrote %d of %d: %r\n", path, n, len b);
	else if(path == "/edit/ctl")
		sys->fprint(sys->fildes(2), "lucictx: writetofile OK: %s <- %s\n", path, text);
	return n;
}

strip(s: string): string
{
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == ' ' || s[len s - 1] == '\t'))
		s = s[0:len s - 1];
	return s;
}

strtoint(s: string): int
{
	n := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c < '0' || c > '9')
			return -1;
		if(n > 214748364 || (n == 214748364 && (c - '0') > 7))
			return -1;
		n = n * 10 + (c - '0');
	}
	if(len s == 0)
		return -1;
	return n;
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}

# --- List reversal helpers ---

revres(l: list of ref Resource): list of ref Resource
{
	r: list of ref Resource;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

revgaps(l: list of ref Gap): list of ref Gap
{
	r: list of ref Gap;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

revbg(l: list of ref BgTask): list of ref BgTask
{
	r: list of ref BgTask;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

revcat(l: list of ref CatalogEntry): list of ref CatalogEntry
{
	r: list of ref CatalogEntry;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}
