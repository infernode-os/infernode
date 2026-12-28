implement LuciConv;

#
# luciconv - Conversation zone for Lucifer
#
# Receives a sub-Image from the WM tiler (lucifer) and renders the
# conversation zone into it.  Runs as an independent goroutine.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Font, Point, Rect, Image, Display, Screen, Pointer: import draw;

include "bufio.m";

include "rlayout.m";

include "lucitheme.m";

include "menu.m";

include "softkbd.m";

include "keyboard.m";
include "mickey.m";
	softkbd: Softkbd;

LuciConv: module
{
	PATH: con "/dis/luciconv.dis";
	init: fn(img: ref Draw->Image, dsp: ref Draw->Display,
	         font: ref Draw->Font, mfont: ref Draw->Font,
	         mountpt: string, actid: int,
	         mouse: chan of ref Draw->Pointer,
	         kbd:   chan of int,
	         evch:  chan of string,
	         rsz:   chan of ref Draw->Image);
};

# --- ADTs ---

ConvMsg: adt {
	role:	string;
	text:	string;
	using:	string;
	rendimg: ref Image;
	dtype:	string;		# "" | "dialogue" | "form"
	title:	string;		# dialogue tile title
	progress: string;	# "0"-"100" or ""
	options: string;	# comma-separated form options
};

TileRect: adt {
	r:   Rect;
	msg: ref ConvMsg;
};

# Clickable button in a dialogue tile
DlgButton: adt {
	rect:  Rect;		# hit-test rectangle of the drawn button
	label: string;		# option text to send as input on click
	msgidx: int;		# index into msgstore of the parent dialogue tile
};

Attr: adt {
	key: string;
	val: string;
};

# --- Module-level state ---

rlay: Rlayout;
DocNode: import rlay;

menumod: Menu;
Popup: import menumod;

stderr: ref Sys->FD;
mainwin: ref Image;		# current zone sub-image
backbuf: ref Image;		# off-screen back buffer for double-buffered redraw

# KLUDGE-MOBILE-ACCORDION-INFR-119
# Mobile mode: bumps input bar height + mic width and adds a
# visible Send button. Set in init() by reading /env/infmobile.
mobile := 0;
sendrect: Rect;
display_g: ref Display;
mainfont: ref Font;
monofont_g: ref Font;
mountpt_g: string;
actid_g := -1;

# Colors
bgcol: ref Image;
accentcol: ref Image;
textcol: ref Image;
text2col: ref Image;
dimcol: ref Image;
humancol: ref Image;
veltrocol: ref Image;
inputcol: ref Image;
cursorcol: ref Image;
redcol: ref Image;
codebgcol_g: ref Image;
progbgcol: ref Image;
progfgcol: ref Image;
progtextcol: ref Image;	# text on the bar's fill
onaccentcol: ref Image;	# text on an accent fill (Send, REC)
bordercol: ref Image;

# Conversation state
msgstore: array of ref ConvMsg;
nmsg := 0;
inputbuf: string;
inputpos := 0;		# cursor position within inputbuf
scrollpx := 0;
maxscrollpx := 0;
viewport_h := 400;
lastrendw := 0;
username := "human";
agentname := "";		# agent display name from /lib/veltro/agent-name (branding)

# Voice input state
VOICE_IDLE: con 0;
VOICE_REC: con 1;
voicestate := VOICE_IDLE;
voicech: chan of string;
micrect: Rect;  # Hit area for mic button
inputrect: Rect;  # Hit area for input field

# Tile layout (populated by drawconversation, used for click hit-testing)
tilelayout: array of ref TileRect;
ntiles := 0;

# Dialogue button layout (populated during dialogue tile rendering)
dlgbuttons: array of ref DlgButton;
ndlgbuttons := 0;

# --- init ---

init(img: ref Draw->Image, dsp: ref Draw->Display,
     font: ref Draw->Font, mfont: ref Draw->Font,
     mountpt: string, actid: int,
     mouse: chan of ref Draw->Pointer,
     kbd:   chan of int,
     evch:  chan of string,
     rsz:   chan of ref Draw->Image)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	stderr = sys->fildes(2);

	# KLUDGE-MOBILE-ACCORDION-INFR-119 — same env var lucifer.b reads.
	(ok, st) := sys->stat("/env/infmobile");
	if(ok == 0 && st.length > big 0) {
		fd := sys->open("/env/infmobile", Sys->OREAD);
		if(fd != nil) {
			buf := array[16] of byte;
			n := sys->read(fd, buf, len buf);
			if(n > 0 && buf[0] == byte '1')
				mobile = 1;
		}
	}

	mainwin = img;
	display_g = dsp;
	mainfont = font;
	monofont_g = mfont;
	mountpt_g = mountpt;
	actid_g = actid;

	# Create colors from theme
	lucitheme := load Lucitheme Lucitheme->PATH;
	if(lucitheme == nil) {
		sys->fprint(sys->fildes(2), "luciconv: cannot load lucitheme: %r\n");
		return;
	}
	th := lucitheme->gettheme();
	bgcol = dsp.color(th.bg);
	accentcol = dsp.color(th.accent);
	textcol = dsp.color(th.text);
	text2col = dsp.color(th.text2);
	dimcol = dsp.color(th.dim);
	humancol = dsp.color(th.human);
	veltrocol = dsp.color(th.veltro);
	inputcol = dsp.color(th.input);
	cursorcol = dsp.color(th.cursor);
	redcol = dsp.color(th.red);
	codebgcol_g = dsp.color(th.codebg);
	progbgcol = dsp.color(th.progbg);
	progfgcol = dsp.color(th.progfg);
	progtextcol = dsp.color(lucitheme->readable(th.text, th.progfg));
	onaccentcol = dsp.color(lucitheme->readable(th.bg, th.accent));
	bordercol = dsp.color(th.border);

	# Load rlayout for markdown rendering
	rlay = load Rlayout Rlayout->PATH;
	if(rlay != nil)
		rlay->init(dsp);

	# Load menu module
	menumod = load Menu Menu->PATH;
	if(menumod == nil)
		sys->fprint(stderr, "luciconv: cannot load menu: %r\n");
	else
		menumod->init(display_g, mainfont);


	# Soft-keyboard helper (INFR-166). The slide depends on knowing
	# the focused widget's actual rect; null load is non-fatal — we
	# fall back to the legacy "kbd on/off via /dev/consctl" path.
	softkbd = load Softkbd Softkbd->PATH;
	if(softkbd != nil)
		softkbd->init();

	inputbuf = "";
	inputpos = 0;
	username = readdevuser();
	# Agent display name (branding); empty => fall back to the raw role string.
	an := readfile("/lib/veltro/agent-name");
	if(an != nil) {
		while(len an > 0 && (an[len an-1] == '\n' || an[len an-1] == ' ' || an[len an-1] == '\t' || an[len an-1] == '\r'))
			an = an[:len an-1];
		agentname = an;
	}
	voicech = chan of string;
	micnotify = chan[1] of int;
	msgstore = array[32] of ref ConvMsg;
	nmsg = 0;

	if(actid >= 0)
		loadmessages();

	redrawconv();

	# Event loop
	prevbuttons := 0;
	for(;;) alt {
	p := <-mouse =>
		wasdown := prevbuttons;
		prevbuttons = p.buttons;
		# the microphone let go: what was said while it was held is sent
		# (a finger held still becomes button 3 after half a second:
		# the key is down until every button is up, and nothing else
		# sees that press)
		if(micpressed) {
			if(p.buttons == 0) {
				micpressed = 0;
				if(mickey != nil)
					mickey->up(p.msec);
				redrawconv();
			}
			continue;
		}
		# Scroll wheel (buttons 8=up, 16=down)
		if(p.buttons & 8) {
			scrollpx += mainfont.height * 3;
			if(scrollpx > maxscrollpx)
				scrollpx = maxscrollpx;
			redrawconv();
		} else if(p.buttons & 16) {
			scrollpx -= mainfont.height * 3;
			if(scrollpx < 0)
				scrollpx = 0;
			redrawconv();
		}
		# Button-1 just pressed
		if(p.buttons == 1 && wasdown == 0) {
			# Mobile soft keyboard: raise it only when the input field
			# is tapped; hide it on any other tap in the chat zone.
			if(mobile) {
				onmic := micrect.dx() > 0 && micrect.contains(p.xy);
				onsend := sendrect.dx() > 0 && sendrect.contains(p.xy);
				if(onmic || onsend) {
					# the microphone and Send lie in the input's row
					# and are not the input: a press on them leaves
					# the keyboard as it is (raised under a finger
					# holding the microphone, the keyboard took the
					# rest of the press, its letting go included)
				} else if(inputrect.dx() > 0 && inputrect.contains(p.xy)) {
					# INFR-166: tell SDL the actual focused
					# widget rect (in window points) so it
					# slides this widget — not a hard-coded
					# 56pt strip — above the keyboard.
					if(softkbd != nil)
						softkbd->set_rect(
							inputrect.min.x,
							inputrect.min.y,
							inputrect.dx(),
							inputrect.dy());
					reqkbd(1);
				} else {
					reqkbd(0);
					if(softkbd != nil)
						softkbd->clear_rect();
				}
			}
			# KLUDGE-MOBILE-ACCORDION-INFR-119 — Send button hit
			# test before any other handlers. Same effect as
			# pressing Return on desktop: submit inputbuf if
			# non-empty, then clear it.
			if(mobile && sendrect.dx() > 0 && sendrect.contains(p.xy)) {
				if(len inputbuf > 0) {
					sendinput(inputbuf);
					inputbuf = "";
					inputpos = 0;
				}
				redrawconv();
			} else
			# Check mic button first
			if(micrect.dx() > 0 && micrect.contains(p.xy)) {
				micpressed = 1;
				startvoice(1, p.msec);
				redrawconv();
			} else {
				# Check for dialogue button clicks first
				dlghandled := 0;
				for(di := 0; di < ndlgbuttons; di++) {
					db := dlgbuttons[di];
					if(db != nil && db.rect.contains(p.xy)) {
						dlgbuttonclick(db.label, db.msgidx);
						dlghandled = 1;
						redrawconv();
						break;
					}
				}
				# Normal tile snarf (non-dialogue)
				if(!dlghandled) {
					for(tj := 0; tj < ntiles; tj++) {
						if(tilelayout[tj] != nil && tilelayout[tj].r.contains(p.xy)) {
							writetosnarf(tilelayout[tj].msg.text);
							break;
						}
					}
				}
			}
		}
		# Button-3 press: context menu
		if((p.buttons & 4) != 0 && (wasdown & 4) == 0) {
			if(inputrect.dx() > 0 && inputrect.contains(p.xy)) {
				# Input field context menu
				if(menumod != nil) {
					items := array[] of {"Copy", "Paste"};
					pop := menumod->new(items);
					result := pop.show(mainwin, p.xy, mouse);
					if(result == 0) {
						# Copy input buffer to snarf
						if(len inputbuf > 0)
							writetosnarf(inputbuf);
					} else if(result == 1) {
						# Paste from snarf into input buffer at cursor
						s := readfromsnarf();
						if(s != nil && len s > 0) {
							inputbuf = inputbuf[0:inputpos] + s + inputbuf[inputpos:];
							inputpos += len s;
						}
					}
					redrawconv();
				}
			} else {
				for(ti := 0; ti < ntiles; ti++) {
					if(tilelayout[ti] != nil && tilelayout[ti].r.contains(p.xy)) {
						msg := tilelayout[ti].msg;
						if(msg != nil && menumod != nil) {
							items := array[] of {"Copy"};
							pop := menumod->new(items);
							result := pop.show(mainwin, p.xy, mouse);
							if(result == 0)
								writetosnarf(msg.text);
							redrawconv();
						}
						break;
					}
				}
			}
			prevbuttons = 0;
		}
	k := <-kbd =>
		case k {
		0 =>
			# NUL.  Ctrl+Space is Lucifer's microphone (dictate(1)),
			# taken before keys are routed, so it does not come here
			startvoice(0, 0);
		1 =>
			# Ctrl-A — beginning of line
			inputpos = 0;
		2 =>
			# Ctrl-B — back one character
			if(inputpos > 0)
				inputpos--;
		4 or 127 =>
			# Ctrl-D, or Delete (DEL) — delete character at cursor
			if(inputpos < len inputbuf)
				inputbuf = inputbuf[0:inputpos] + inputbuf[inputpos+1:];
		5 =>
			# Ctrl-E — end of line
			inputpos = len inputbuf;
		6 =>
			# Ctrl-F — forward one character
			if(inputpos < len inputbuf)
				inputpos++;
		8 =>
			# Backspace / Ctrl-H — delete character before cursor
			if(inputpos > 0) {
				inputbuf = inputbuf[0:inputpos-1] + inputbuf[inputpos:];
				inputpos--;
			}
		11 =>
			# Ctrl-K — kill from cursor to end of line
			inputbuf = inputbuf[0:inputpos];
		'\n' or 13 =>
			# Enter — send input
			if(len inputbuf > 0) {
				sendinput(inputbuf);
				inputbuf = "";
				inputpos = 0;
			}
		21 =>
			# Ctrl-U — kill whole line
			inputbuf = "";
			inputpos = 0;
		23 =>
			# Ctrl-W — delete word back
			if(inputpos > 0) {
				p := inputpos;
				# Skip trailing whitespace
				while(p > 0 && (inputbuf[p-1] == ' ' || inputbuf[p-1] == '\t'))
					p--;
				# Skip word characters
				while(p > 0 && inputbuf[p-1] != ' ' && inputbuf[p-1] != '\t')
					p--;
				inputbuf = inputbuf[0:p] + inputbuf[inputpos:];
				inputpos = p;
			}
		27 =>
			# Escape — clear buffer
			inputbuf = "";
			inputpos = 0;
		Keyboard->Left =>
			if(inputpos > 0)
				inputpos--;
		Keyboard->Right =>
			if(inputpos < len inputbuf)
				inputpos++;
		Keyboard->Home =>
			inputpos = 0;
		Keyboard->End =>
			inputpos = len inputbuf;
		Keyboard->Pgup or 16rF00E =>
			# Page Up — half viewport
			scrollpx += viewport_h / 2;
			if(scrollpx > maxscrollpx)
				scrollpx = maxscrollpx;
		Keyboard->Pgdown or 16rF00F =>
			# Page Down — half viewport
			scrollpx -= viewport_h / 2;
			if(scrollpx < 0)
				scrollpx = 0;
		* =>
			# a character: not a key keyboard.h gives (the arrows the
			# cases above do not take, a function key), which were typed
			# as private-use glyphs
			if(k >= 32 && k < 16rFFFF && !(k >= Keyboard->Spec && k <= Keyboard->Specend)) {
				ch := "x";
				ch[0] = k;
				inputbuf = inputbuf[0:inputpos] + ch + inputbuf[inputpos:];
				inputpos++;
			}
		}
		redrawconv();
	<-micnotify =>
		redrawconv();
	vtext := <-voicech =>
		# Voice transcription result received
		voicestate = VOICE_IDLE;
		if(vtext != nil && vtext != "" && !hasprefix(vtext, "error:")) {
			inputbuf = vtext;
			sendinput(inputbuf);
			inputbuf = "";
			inputpos = 0;
		}
		redrawconv();
	ev := <-evch =>
		handleevent(ev);
		redrawconv();
	newimg := <-rsz =>
		mainwin = newimg;
		# Skip the redraw when the sub-image is a 1×1 mobile-accordion
		# sentinel (the collapsed-zone placeholder lucifer.b hands us
		# to keep mainscr.newwindow happy). Running drawconversation
		# against a degenerate zone corrupts module-global geometry
		# (inputrect, micrect, tilelayout) and leaves the next *real*
		# resize unable to repaint. See INFR-121 "display does not
		# always refresh".
		if(mainwin.r.dx() < 16 || mainwin.r.dy() < 16)
			;
		else {
			for(ri := 0; ri < nmsg; ri++)
				msgstore[ri].rendimg = nil;
			lastrendw = 0;
			redrawconv();
		}
	}
}

handleevent(ev: string)
{
	if(hasprefix(ev, "switchactivity ")) {
		newid := strtoint(ev[len "switchactivity ":]);
		if(newid >= 0) {
			actid_g = newid;
			loadmessages();
		}
	} else if(hasprefix(ev, "conversation update ")) {
		idx := strtoint(ev[len "conversation update ":]);
		if(idx >= 0)
			updatemessage(idx);
	} else if(hasprefix(ev, "conversation ")) {
		idx := strtoint(ev[len "conversation ":]);
		if(idx >= 0)
			loadmessage(idx);
	} else if(hasprefix(ev, "theme ")) {
		reloadcolors();
	}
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
	humancol = display_g.color(th.human);
	veltrocol = display_g.color(th.veltro);
	inputcol = display_g.color(th.input);
	cursorcol = display_g.color(th.cursor);
	redcol = display_g.color(th.red);
	codebgcol_g = display_g.color(th.codebg);
	progbgcol = display_g.color(th.progbg);
	progfgcol = display_g.color(th.progfg);
	progtextcol = display_g.color(lucitheme->readable(th.text, th.progfg));
	onaccentcol = display_g.color(lucitheme->readable(th.bg, th.accent));
	bordercol = display_g.color(th.border);
	# INFR-35: menu.b caches theme colours at init() and has no retheme,
	# so re-init it here. Dialogue-tile buttons are now drawn inline from
	# the live palette, so they pick up theme switches for free.
	if(menumod != nil)
		menumod->retheme(display_g);
	# Invalidate rendered message caches so they redraw with new colours
	for(i := 0; i < nmsg; i++)
		msgstore[i].rendimg = nil;
	lastrendw = 0;
	# The cache invalidation above is silent until something else redraws
	# this zone -- a new message, an activity switch. Nothing else does,
	# on a theme switch: repaint now, with the colours just reloaded.
	redrawconv();
}

# --- Drawing ---

redrawconv()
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
	drawconversation(mainwin.r);
	if(backbuf != nil) {
		mainwin = front;
		mainwin.draw(mainwin.r, backbuf, nil, backbuf.r.min);
	}
	mainwin.flush(Draw->Flushnow);
}

drawconversation(zone: Rect)
{
	pad := 8;
	inputh := mainfont.height + 2 * pad;
	if(mobile) {
		pad = 16;
		inputh = mainfont.height * 2 + 2 * pad;
		if(inputh < 132) inputh = 132;	# 44pt finger tap target
	}
	msgy := zone.max.y - inputh - 2;

	# Draw input field at bottom
	inputr := Rect((zone.min.x + pad, zone.max.y - inputh),
		(zone.max.x - pad, zone.max.y));
	inputrect = inputr;
	mainwin.draw(inputr, inputcol, nil, (0, 0));

	# Send button — mobile only. Sits between the input area and
	# the mic button. Tapping it submits the current inputbuf, same
	# as Return on desktop. Without it there's no visible affordance
	# on a phone, where the soft keyboard's Enter key often hides
	# behind the IME.
	sendrect = Rect((0, 0), (0, 0));
	sendw := 0;
	if(mobile) {
		sendw = mainfont.width("Send") + 2 * pad;
		if(sendw < 132) sendw = 132;	# 44pt finger tap target
		sendx := inputr.max.x - sendw;
		sendy := inputr.min.y;
		sendrect = Rect((sendx, sendy), (inputr.max.x, inputr.max.y));
		mainwin.draw(sendrect, accentcol, nil, (0, 0));
		sty := sendy + (inputh - mainfont.height) / 2;
		mainwin.text((sendx + pad, sty), onaccentcol, (0, 0), mainfont, "Send");
	}

	# Mic button at right edge of input (or left of Send on mobile).
	# Tap target floored to 44pt; visual chrome (background fill + label
	# centered) matches the Send button's shape so the user can see
	# what's tappable instead of guessing. REC state inverts to the
	# accent fill so a recording session reads as the active action,
	# matching how Send is drawn.
	miclabel: string;
	micfill: ref Image;
	miccol: ref Image;
	vs := VOICE_IDLE;
	if(mickey != nil)
		vs = mickey->state();
	case vs {
	Mickey->Waiting =>
		miclabel = "...";
		micfill = bordercol;
		miccol  = textcol;	# accent on border read 2:1 in glenda
	Mickey->Open =>
		miclabel = "REC";
		micfill = accentcol;
		miccol  = onaccentcol;
	* =>
		miclabel = "mic";
		micfill = bordercol;	# muted chrome — clearly a button, not the primary action
		miccol  = textcol;
	}
	miclabelw := mainfont.width(miclabel);
	micw := miclabelw + 2 * pad;
	if(mobile && micw < 132) micw = 132;	# 44pt finger tap target
	micx := inputr.max.x - micw - sendw;
	if(mobile && sendw > 0)
		micx -= 4;	# small gap between mic and Send
	micy := inputr.min.y;
	micrect = Rect((micx, micy), (micx + micw, inputr.max.y));
	mainwin.draw(micrect, micfill, nil, (0, 0));
	# Shared vertical baseline for everything on the input row.
	ity := inputr.min.y + (inputh - mainfont.height) / 2;
	# Centre the mic label inside its filled rect (horizontal).
	miclblx := micx + (micw - miclabelw) / 2;
	mainwin.text((miclblx, ity), miccol, (0, 0), mainfont, miclabel);
	# Hairline separator between the input area and the mic button.
	mainwin.draw(Rect((micx - 1, micy + 4), (micx, inputr.max.y - 4)),
		dimcol, nil, (0, 0));

	# Input text — scroll so cursor is always visible
	itx := inputr.min.x + pad;
	maxitw := inputr.dx() - 2 * pad - 8 - micw - sendw;
	cw := 8;

	# Clamp inputpos
	if(inputpos < 0)
		inputpos = 0;
	if(inputpos > len inputbuf)
		inputpos = len inputbuf;

	# Find a visible window of inputbuf that keeps the cursor in view.
	# Start by including the cursor position, then expand left/right.
	vstart := inputpos;
	vend := inputpos;

	# Expand right first
	while(vend < len inputbuf && mainfont.width(inputbuf[vstart:vend+1]) + cw <= maxitw)
		vend++;
	# Expand left
	while(vstart > 0 && mainfont.width(inputbuf[vstart-1:vend]) + cw <= maxitw)
		vstart--;

	itext := inputbuf[vstart:vend];
	mainwin.text((itx, ity), textcol, (0, 0), mainfont, itext);
	# why the microphone did not open, where what was said would have
	# been, until something is typed or it is pressed again
	if(len inputbuf == 0 && mickey != nil && (mwhy := mickey->why()) != nil) {
		if(len mwhy > 1 && mwhy[0] >= 'a' && mwhy[0] <= 'z')
			mwhy[0] += 'A' - 'a';
		while(len mwhy > 4 && mainfont.width(mwhy) + cw + pad > maxitw)
			mwhy = mwhy[0:len mwhy - 4] + "...";
		mainwin.text((itx + cw + pad, ity), dimcol, (0, 0), mainfont, mwhy);
	}

	# Block cursor at cursor position within visible text
	pre := inputbuf[vstart:inputpos];
	ch := mainfont.height;
	cx := itx + mainfont.width(pre);
	cy := ity;
	mainwin.draw(Rect((cx, cy), (cx + cw, cy + ch)), cursorcol, nil, (0, 0));

	if(nmsg == 0) {
		drawcentertext(Rect((zone.min.x, zone.min.y), (zone.max.x, msgy)),
			"No messages yet");
		return;
	}

	# Reset tile layout
	tilelayout = array[nmsg + 1] of ref TileRect;
	ntiles = 0;
	dlgbuttons = array[nmsg * 8] of ref DlgButton;  # up to 8 buttons per dialogue
	ndlgbuttons = 0;

	tilegap := 4;
	tpadv := 3;
	tilew := zone.dx() - 2 * pad;
	tilex := zone.min.x + pad;

	# Invalidate render cache on width change
	if(tilew != lastrendw) {
		for(ci := 0; ci < nmsg; ci++)
			msgstore[ci].rendimg = nil;
		lastrendw = tilew;
	}

	marr := msgstore;

	# Pass 1: estimate heights
	harr := array[nmsg] of int;
	total_h := 0;
	for(pi := 0; pi < nmsg; pi++) {
		# Dialogue tiles have their own height calculation
		if(marr[pi].dtype == "dialogue" || marr[pi].dtype == "form") {
			DLGPAD := 8;
			PROGBAR_H := 10;
			BTNROW_H := 24;
			h := DLGPAD;
			if(marr[pi].title != "")
				h += mainfont.height + 4;
			t := strip(marr[pi].text);
			if(t != "") {
				ls := wraptext(t, tilew - 2 * DLGPAD);
				n := 0;
				for(wl := ls; wl != nil; wl = tl wl)
					n++;
				h += n * mainfont.height + 4;
			}
			if(marr[pi].progress != "")
				h += PROGBAR_H + 6;
			if(marr[pi].options != "") {
				if(mobile) {
					# Mobile: each option is its own full-width,
					# finger-sized row stacked vertically.
					mbtnh := mainfont.height + 24;
					if(mbtnh < 132) mbtnh = 132;	# 44pt finger tap target
					(nil, mopts) := sys->tokenize(marr[pi].options, ",");
					for(; mopts != nil; mopts = tl mopts)
						h += mbtnh + 6;
				} else
					h += dlgbuttonrows(marr[pi].options,
						tilew - 2 * DLGPAD) * (BTNROW_H + 4);
			}
			h += DLGPAD;
			harr[pi] = h;
			total_h += h + tilegap;
			continue;
		}
		# Skip empty messages (e.g. tool_use responses with no text content)
		# and stale streaming cursors ("▌", "…") left by dropped events.
		t := strip(marr[pi].text);
		if(t == "" || t == "▌" || t == "…") {
			harr[pi] = 0;
			continue;
		}
		imgh: int;
		if(marr[pi].rendimg != nil)
			imgh = marr[pi].rendimg.r.dy();
		else {
			ls := wraptext(marr[pi].text, tilew - 8);
			n := 0;
			for(wl := ls; wl != nil; wl = tl wl)
				n++;
			imgh = n * mainfont.height;
		}
		harr[pi] = mainfont.height + imgh + 2 * tpadv;
		total_h += harr[pi] + tilegap;
	}

	viewport_h = msgy - zone.min.y;
	newmax := total_h - viewport_h;
	if(newmax < 0)
		newmax = 0;
	maxscrollpx = newmax;
	if(scrollpx > maxscrollpx)
		scrollpx = maxscrollpx;

	# Pass 2: render visible messages
	codebg := codebgcol_g;
	ey := msgy + scrollpx;
	for(ri := nmsg - 1; ri >= 0; ri--) {
		if(harr[ri] == 0)
			continue;
		tiletop_e := ey - harr[ri] - tilegap;
		if(tiletop_e >= msgy) {
			ey = tiletop_e;
			continue;
		}
		if(tiletop_e + harr[ri] <= zone.min.y)
			break;
		streaming := len marr[ri].text > 0 &&
			marr[ri].text[len marr[ri].text - 1] == 16r258C;
		if(marr[ri].rendimg == nil && rlay != nil && marr[ri].role != "human" &&
				marr[ri].dtype != "dialogue" && marr[ri].dtype != "form" &&
				!streaming) {
			bgc_r := veltrocol;
			style_r := ref Rlayout->Style(
				tilew, 4,
				mainfont, monofont_g,
				textcol, bgc_r, accentcol, codebg,
				100
			);
			(img, nil) := rlay->render(rlay->parsemd(marr[ri].text), style_r);
			marr[ri].rendimg = img;
			if(img != nil)
				harr[ri] = mainfont.height + img.r.dy() + 2 * tpadv;
		}
		ey = tiletop_e;
	}

	# Draw messages bottom-up
	y := msgy + scrollpx;
	for(i := nmsg - 1; i >= 0; i--) {
		tileh := harr[i];
		if(tileh == 0)
			continue;
		tiletop := y - tileh - tilegap;

		if(tiletop >= msgy) {
			y = tiletop;
			continue;
		}
		if(tiletop + tileh <= zone.min.y)
			break;

		msg := marr[i];
		isdialogue := msg.dtype == "dialogue" || msg.dtype == "form";
		human := msg.role == "human" && !isdialogue;
		errrole := msg.role == "error" && !isdialogue;
		tilecol: ref Image;
		rolecol: ref Image;
		if(isdialogue) {
			tilecol = veltrocol;
			rolecol = accentcol;
		} else if(human) {
			tilecol = humancol;
			rolecol = text2col;
		} else if(errrole) {
			tilecol = redcol;
			rolecol = textcol;
		} else {
			tilecol = veltrocol;
			rolecol = accentcol;
		}

		drawtop := tiletop;
		if(drawtop < zone.min.y) drawtop = zone.min.y;
		drawbot := tiletop + tileh;
		if(drawbot > msgy) drawbot = msgy;
		if(drawtop < drawbot) {
			tiler := Rect((tilex, drawtop), (tilex + tilew, drawbot));
			mainwin.draw(tiler, tilecol, nil, (0, 0));
		}
		if(ntiles < len tilelayout)
			tilelayout[ntiles++] = ref TileRect(
				Rect((tilex, tiletop), (tilex + tilew, tiletop + tileh)), msg);

		if(isdialogue) {
			DLGPAD := 8;
			PROGBAR_H := 10;
			BTNROW_H := 24;
			dx := tilex + DLGPAD;
			dw := tilew - 2 * DLGPAD;
			dy := tiletop + DLGPAD;

			# Title
			if(msg.title != "") {
				if(dy >= zone.min.y && dy + mainfont.height <= msgy)
					mainwin.text((dx, dy), accentcol, (0, 0), mainfont, msg.title);
				dy += mainfont.height + 4;
			}

			# Body text
			bodytext := strip(msg.text);
			if(bodytext != "") {
				lines := wraptext(bodytext, dw);
				for(ll := lines; ll != nil; ll = tl ll) {
					if(dy >= msgy) break;
					if(dy + mainfont.height > zone.min.y)
						mainwin.text((dx, dy), textcol, (0, 0), mainfont, hd ll);
					dy += mainfont.height;
				}
				dy += 4;
			}

			# Progress bar
			if(msg.progress != "") {
				pct := strtoint(msg.progress);
				if(pct < 0) pct = 0;
				if(pct > 100) pct = 100;
				barr := Rect((dx, dy), (dx + dw, dy + PROGBAR_H));
				if(barr.min.y < msgy && barr.max.y > zone.min.y) {
					mainwin.draw(barr, progbgcol, nil, (0, 0));
					if(pct > 0) {
						fillw := dw * pct / 100;
						fillr := Rect((dx, dy), (dx + fillw, dy + PROGBAR_H));
						mainwin.draw(fillr, progfgcol, nil, (0, 0));
					}
					pctstr := string pct + "%";
					ptw := mainfont.width(pctstr);
					if(PROGBAR_H >= mainfont.height) {
						pty := dy + (PROGBAR_H - mainfont.height) / 2;
						tp := Point(dx + (dw - ptw) / 2, pty);
						mainwin.text(tp, textcol, (0, 0), mainfont, pctstr);
						# where the text is over the fill, the fill's text
						if(pct > 0){
							oclip := mainwin.clipr;
							fr := Rect((dx, dy), (dx + dw * pct / 100, dy + PROGBAR_H));
							ok: int;
							(fr, ok) = fr.clip(oclip);
							if(ok){
								mainwin.clipr = fr;
								mainwin.text(tp, progtextcol, (0, 0), mainfont, pctstr);
							}
							mainwin.clipr = oclip;
						}
					}
				}
				dy += PROGBAR_H + 6;
			}

			# Option buttons — drawn inline (flat 2D brutalist), no toolkit
			if(msg.options != "") {
				(nil, opts) := sys->tokenize(msg.options, ",");
				if(mobile) {
					# Mobile: stack options vertically as full-width,
					# finger-sized rows.  The old horizontal layout packed
					# them onto one line (tiny tap targets) and silently
					# dropped any that didn't fit the narrow width.
					mbtnh := mainfont.height + 24;
					if(mbtnh < 132) mbtnh = 132;	# 44pt finger tap target
					for(; opts != nil; opts = tl opts) {
						opt := hd opts;
						br := Rect((dx, dy), (dx + dw, dy + mbtnh));
						if(br.min.y < msgy && br.max.y > zone.min.y) {
							drawdlgbutton(br, opt);
							if(ndlgbuttons < len dlgbuttons)
								dlgbuttons[ndlgbuttons++] = ref DlgButton(br, opt, i);
						}
						dy += mbtnh + 6;
					}
				} else {
					# Wrap onto further rows rather than dropping the
					# overflow — dlgbuttonrows() budgeted the height.
					bx := dx;
					for(; opts != nil; opts = tl opts) {
						opt := hd opts;
						bw := mainfont.width(opt) + 24;
						if(bx > dx && bx + bw > dx + dw) {
							bx = dx;
							dy += BTNROW_H + 4;
						}
						br := Rect((bx, dy), (bx + bw, dy + BTNROW_H));
						if(br.min.y < msgy && br.max.y > zone.min.y) {
							drawdlgbutton(br, opt);
							if(ndlgbuttons < len dlgbuttons)
								dlgbuttons[ndlgbuttons++] = ref DlgButton(br, opt, i);
						}
						bx += bw + 8;
					}
					dy += BTNROW_H + 4;
				}
			}

			y = tiletop;
			continue;
		}

		ty := tiletop + tpadv;
		rolelabel := msg.role;
		if(human)
			rolelabel = username;
		else if(!errrole && agentname != "")
			rolelabel = agentname;
		if(ty >= zone.min.y && ty + mainfont.height <= msgy) {
			if(human)
				mainwin.text((tilex + tilew - mainfont.width(rolelabel), ty),
					rolecol, (0, 0), mainfont, rolelabel);
			else
				mainwin.text((tilex, ty), rolecol, (0, 0), mainfont, rolelabel);
		}
		ty += mainfont.height;

		if(human) {
			lines := wraptext(msg.text, tilew - 8);
			for(ll := lines; ll != nil; ll = tl ll) {
				if(ty >= msgy) break;
				if(ty + mainfont.height > zone.min.y) {
					lx := tilex + tilew - mainfont.width(hd ll);
					mainwin.text((lx, ty), textcol, (0, 0), mainfont, hd ll);
				}
				ty += mainfont.height;
			}
		} else if(errrole) {
			lines := wraptext(msg.text, tilew - 8);
			for(ll := lines; ll != nil; ll = tl ll) {
				if(ty >= msgy) break;
				if(ty + mainfont.height > zone.min.y)
					mainwin.text((tilex, ty), textcol, (0, 0), mainfont, hd ll);
				ty += mainfont.height;
			}
		} else if(msg.rendimg != nil) {
			imgh := msg.rendimg.r.dy();
			srcy := 0;
			dsty := ty;
			if(dsty < zone.min.y) {
				srcy = zone.min.y - dsty;
				dsty = zone.min.y;
			}
			enddsty := ty + imgh;
			if(enddsty > msgy) enddsty = msgy;
			if(dsty < enddsty)
				mainwin.draw(Rect((tilex, dsty), (tilex + tilew, enddsty)),
					msg.rendimg, nil, (0, srcy));
		} else {
			lines := wraptext(msg.text, tilew - 8);
			for(ll := lines; ll != nil; ll = tl ll) {
				if(ty >= msgy) break;
				if(ty + mainfont.height > zone.min.y)
					mainwin.text((tilex, ty), textcol, (0, 0), mainfont, hd ll);
				ty += mainfont.height;
			}
		}

		y = tiletop;
	}
}

# Handle a dialogue button click: write response to input for the
# blocking reader (pretoolapproval), then update the dialogue tile
# to show the result. Does NOT create a human message tile.
dlgbuttonclick(label: string, msgidx: int)
{
	if(actid_g >= 0) {
		path := sys->sprint("%s/activity/%d/conversation/input", mountpt_g, actid_g);
		fd := sys->open(path, Sys->OWRITE);
		if(fd != nil) {
			b := array of byte label;
			sys->write(fd, b, len b);
			fd = nil;
		}
	}
	if(actid_g >= 0 && msgidx >= 0 && msgidx < nmsg) {
		# Clear buttons FIRST to prevent double-click
		msgstore[msgidx].options = "";
		msgstore[msgidx].rendimg = nil;

		# Update title to show result (e.g. "Allowed" or "Denied")
		newtitle := label + "ed";
		if(label == "Deny")
			newtitle = "Denied";
		msgstore[msgidx].title = newtitle;

		# Persist to server
		ctlpath := sys->sprint("%s/activity/%d/conversation/ctl", mountpt_g, actid_g);
		ctlfd := sys->open(ctlpath, Sys->OWRITE);
		if(ctlfd != nil) {
			upd := sys->sprint("update idx=%d options= title=%s",
				msgidx, newtitle);
			b := array of byte upd;
			sys->write(ctlfd, b, len b);
			ctlfd = nil;
		}
	}
}

drawcentertext(r: Rect, text: string)
{
	tw := mainfont.width(text);
	tx := r.min.x + (r.dx() - tw) / 2;
	ty := r.min.y + (r.dy() - mainfont.height) / 2;
	mainwin.text((tx, ty), dimcol, (0, 0), mainfont, text);
}

# A flat 2D brutalist dialogue-option button: a filled rect with a 1px
# border and a centred accent label.  No bevel — brutalism is 2D.
drawdlgbutton(r: Rect, label: string)
{
	mainwin.draw(r, inputcol, nil, (0, 0));
	mainwin.draw(Rect(r.min, (r.max.x, r.min.y + 1)), bordercol, nil, (0, 0));
	mainwin.draw(Rect((r.min.x, r.max.y - 1), r.max), bordercol, nil, (0, 0));
	mainwin.draw(Rect(r.min, (r.min.x + 1, r.max.y)), bordercol, nil, (0, 0));
	mainwin.draw(Rect((r.max.x - 1, r.min.y), r.max), bordercol, nil, (0, 0));
	tw := mainfont.width(label);
	tx := r.min.x + (r.dx() - tw) / 2;
	ty := r.min.y + (r.dy() - mainfont.height) / 2;
	mainwin.text((tx, ty), accentcol, (0, 0), mainfont, label);
}

# --- Namespace loading ---

loadmessages()
{
	nmsg = 0;
	msgstore = array[32] of ref ConvMsg;
	base := sys->sprint("%s/activity/%d/conversation", mountpt_g, actid_g);
	for(i := 0; ; i++) {
		s := readfile(sys->sprint("%s/%d", base, i));
		if(s == nil)
			break;
		s = strip(s);
		attrs := parseattrs(s);
		role := getattr(attrs, "role");
		text := getattr(attrs, "text");
		using := getattr(attrs, "using");
		dtype := getattr(attrs, "dtype");
		title := getattr(attrs, "title");
		progress := getattr(attrs, "progress");
		options := getattr(attrs, "options");
		if(role == nil) role = "?";
		if(text == nil) text = "";
		if(dtype == nil) dtype = "";
		if(title == nil) title = "";
		if(progress == nil) progress = "";
		if(options == nil) options = "";
		appendmsg(ref ConvMsg(role, text, using, nil, dtype, title, progress, options));
	}
}

loadmessage(idx: int)
{
	base := sys->sprint("%s/activity/%d/conversation", mountpt_g, actid_g);
	s := readfile(sys->sprint("%s/%d", base, idx));
	if(s == nil)
		return;
	s = strip(s);
	attrs := parseattrs(s);
	role := getattr(attrs, "role");
	text := getattr(attrs, "text");
	using := getattr(attrs, "using");
	dtype := getattr(attrs, "dtype");
	title := getattr(attrs, "title");
	progress := getattr(attrs, "progress");
	options := getattr(attrs, "options");
	if(role == nil) role = "?";
	if(text == nil) text = "";
	if(dtype == nil) dtype = "";
	if(title == nil) title = "";
	if(progress == nil) progress = "";
	if(options == nil) options = "";
	if(idx < nmsg) {
		msgstore[idx].role = role;
		msgstore[idx].text = text;
		msgstore[idx].using = using;
		msgstore[idx].dtype = dtype;
		msgstore[idx].title = title;
		msgstore[idx].progress = progress;
		msgstore[idx].options = options;
		msgstore[idx].rendimg = nil;
		return;
	}
	msg := ref ConvMsg(role, text, using, nil, dtype, title, progress, options);
	if(role == "human" && nmsg > 0) {
		last := msgstore[nmsg - 1];
		if(last.role == "human" && last.text == text)
			return;
	}
	appendmsg(msg);
	scrollpx = 0;
}

updatemessage(idx: int)
{
	if(idx < 0 || idx >= nmsg)
		return;
	base := sys->sprint("%s/activity/%d/conversation", mountpt_g, actid_g);
	s := readfile(sys->sprint("%s/%d", base, idx));
	if(s == nil)
		return;
	s = strip(s);
	attrs := parseattrs(s);
	text := getattr(attrs, "text");
	if(text == nil) text = "";
	role := getattr(attrs, "role");
	if(role != nil && role != "")
		msgstore[idx].role = role;
	msgstore[idx].text = text;
	# Always sync dialogue fields from server — absence means empty.
	# Without this, cleared fields (e.g. options="" after button click)
	# are omitted from server output and the local value persists.
	dtype := getattr(attrs, "dtype");
	if(dtype == nil) dtype = "";
	msgstore[idx].dtype = dtype;
	title := getattr(attrs, "title");
	if(title == nil) title = "";
	msgstore[idx].title = title;
	progress := getattr(attrs, "progress");
	if(progress == nil) progress = "";
	msgstore[idx].progress = progress;
	options := getattr(attrs, "options");
	if(options == nil) options = "";
	msgstore[idx].options = options;
	msgstore[idx].rendimg = nil;
}

sendinput(text: string)
{
	if(actid_g < 0)
		return;
	scrollpx = 0;
	path := sys->sprint("%s/activity/%d/conversation/input", mountpt_g, actid_g);
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil) {
		sys->fprint(stderr, "luciconv: can't open %s: %r\n", path);
		return;
	}
	b := array of byte text;
	sys->write(fd, b, len b);
}

# --- Voice input ---

mickey: Mickey;
micnotify: chan of int;
micpressed := 0;	# the press on the microphone has not been let go

# the microphone key (mickey.m): held, it hears until let go; tapped,
# until the speaker pauses; what is heard is sent
startvoice(held: int, ms: int)
{
	if(mickey == nil) {
		mickey = load Mickey Mickey->PATH;
		if(mickey == nil) {
			sys->fprint(stderr, "luciconv: cannot load %s: %r\n", Mickey->PATH);
			return;
		}
		mickey->init("/mnt/speech", micnotify);
	}
	mickey->down(held, sys->sprint("%s/activity/%d/conversation/input", mountpt_g, actid_g), ms);
}

# --- Word wrapping ---

# Rows a dialogue's option buttons need at width w (desktop layout).
# The height-measurement pass and the draw pass must agree on this, so
# the arithmetic lives in one place. Buttons wrap: the old single-row
# layout silently dropped any that didn't fit, which the first-run LLM
# wizard now trips over (it offers five).
dlgbuttonrows(options: string, w: int): int
{
	(nil, opts) := sys->tokenize(options, ",");
	if(opts == nil)
		return 0;
	rows := 1;
	bx := 0;
	for(; opts != nil; opts = tl opts) {
		bw := mainfont.width(hd opts) + 24;
		if(bx > 0 && bx + bw > w) {
			rows++;
			bx = 0;
		}
		bx += bw + 8;
	}
	return rows;
}

wraptext(text: string, maxw: int): list of string
{
	if(text == nil || text == "")
		return "" :: nil;

	lines: list of string;
	line := "";

	i := 0;
	while(i < len text) {
		while(i < len text && (text[i] == ' ' || text[i] == '\t'))
			i++;
		if(i >= len text)
			break;
		wstart := i;
		while(i < len text && text[i] != ' ' && text[i] != '\t' && text[i] != '\n')
			i++;
		word := text[wstart:i];

		if(i < len text && text[i] == '\n') {
			if(line != "")
				line += " " + word;
			else
				line = word;
			lines = line :: lines;
			line = "";
			i++;
			continue;
		}

		candidate: string;
		if(line != "")
			candidate = line + " " + word;
		else
			candidate = word;

		if(mainfont.width(candidate) > maxw && line != "") {
			lines = line :: lines;
			line = word;
		} else {
			line = candidate;
		}
	}
	if(line != "")
		lines = line :: lines;
	if(lines == nil)
		return "" :: nil;

	rev: list of string;
	for(; lines != nil; lines = tl lines)
		rev = hd lines :: rev;
	return rev;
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

# --- Helpers ---

writetosnarf(text: string)
{
	fd := sys->open("/dev/snarf", Sys->OWRITE);
	if(fd == nil)
		return;
	b := array of byte text;
	sys->write(fd, b, len b);
}

# Request the on-screen keyboard (touch builds). Writes to /dev/consctl,
# which the SDL3 backend turns into SDL_StartTextInput / SDL_StopTextInput
# so the keyboard surfaces only while the chat input is focused.
reqkbd(on: int)
{
	# through softkbd(2): to InferNode's own keyboard, when it runs
	if(softkbd != nil){
		if(on){
			softkbd->mode(1);	# a chat's words are prose
			softkbd->show(Softkbd->SLIDE);
		}else
			softkbd->show(Softkbd->HIDE);
		return;
	}
	fd := sys->open("/dev/consctl", Sys->OWRITE);
	if(fd == nil)
		return;
	if(on)
		sys->fprint(fd, "kbd on");
	else
		sys->fprint(fd, "kbd off");
}

readfromsnarf(): string
{
	fd := sys->open("/dev/snarf", Sys->OREAD);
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

readdevuser(): string
{
	fd := sys->open("/dev/user", Sys->OREAD);
	if(fd == nil)
		return "human";
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "human";
	s := string buf[0:n];
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == ' '))
		s = s[0:len s - 1];
	if(len s == 0)
		return "human";
	# Android's name for the app's own user (u0_a396) is nobody's name
	if(len s > 3 && s[0] == 'u' && s[1] >= '0' && s[1] <= '9') {
		for(i := 2; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
			;
		if(i + 1 < len s && s[i] == '_' && s[i+1] == 'a')
			return "you";
	}
	return s;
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

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}

# --- Message store ---

appendmsg(m: ref ConvMsg)
{
	# O(1) append using array-backed store
	if(nmsg >= len msgstore) {
		newcap := len msgstore * 2;
		if(newcap < 32)
			newcap = 32;
		ns := array[newcap] of ref ConvMsg;
		ns[0:] = msgstore[0:nmsg];
		msgstore = ns;
	}
	msgstore[nmsg++] = m;
}
