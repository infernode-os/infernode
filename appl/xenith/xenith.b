implement Xenith;

include "common.m";
include "lucitheme.m";

sys : Sys;
bufio : Bufio;
workdir : Workdir;
drawm : Draw;
styx : Styx;
xenith : Xenith;
gui : Gui;
graph : Graph;
dat : Dat;
framem : Framem;
utils : Utils;
regx : Regx;
scrl : Scroll;
textm : Textm;
filem : Filem;
windowm : Windowm;
rowm : Rowm;
columnm : Columnm;
bufferm : Bufferm;
diskm : Diskm;
exec : Exec;
look : Look;
timerm : Timerm;
fsys : Fsys;
xfidm : Xfidm;
plumbmsg : Plumbmsg;
editm: Edit;
editlog: Editlog;
editcmd: Editcmd;
styxaux: Styxaux;
asyncio: Asyncio;
docview: Docview;
docevc: chan of ref Sheetview->Ev;

sprint : import sys;
BACK, HIGH, BORD, TEXT, HTEXT, NCOL : import Framem;
Point, Rect, Font, Image, Display, Pointer: import drawm;
TRUE, FALSE, maxtab : import dat;
Ref, Reffont, Command, Timer, Lock, Cursor, Dirlist, ConsMsg : import dat;
row, reffont, activecol, mouse, typetext, mousetext, barttext, argtext, seltext, button, modbutton, colbutton, arrowcursor, boxcursor, plumbed : import dat;
Xfid : import xfidm;
cmouse, ckeyboard, cwait, ccommand, ckill, cxfidalloc, cxfidfree, cerr, ccons, cplumb, cedit, casync, scrollstate : import dat;
AsyncMsg : import asyncio;
font, bflush, balloc, draw : import graph;
Arg, PNPROC, PNGROUP : import utils;
arginit, argopt, argf, error, warning, postnote : import utils;
yellow, green, red, blue, black, white, mainwin, display : import gui;
Disk : import diskm;
Row : import rowm;
Column : import columnm;
Window : import windowm;
Text, Tag, Body, Columntag : import textm;
Buffer : import bufferm;
snarfbuf : import exec;
Msg : import plumbmsg;

tfd : ref Sys->FD;
lasttime : int;
embedded := 0;	# 1 when running inside lucifer's presentation zone (not standalone)

init(ctxt : ref Draw->Context, argl : list of string)
{
	xenithctxt = ctxt;

	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);

	{
		# tfd = sys->create("./time", Sys->OWRITE, 8r600);
		# lasttime = sys->millisec();
		bufio = load Bufio Bufio->PATH;
		workdir = load Workdir Workdir->PATH;
		drawm = load Draw Draw->PATH;
	
		styx = load Styx Styx->PATH;
	
		xenith = load Xenith SELF;
	
		gui = load Gui path(Gui->PATH);
		graph = load Graph path(Graph->PATH);
		dat = load Dat path(Dat->PATH);
		framem = load Framem path(Framem->PATH);
		utils = load Utils path(Utils->PATH);
		regx = load Regx path(Regx->PATH);
		scrl = load Scroll path(Scroll->PATH);
		textm = load Textm path(Textm->PATH);
		filem = load Filem path(Filem->PATH);
		windowm = load Windowm path(Windowm->PATH);
		rowm = load Rowm path(Rowm->PATH);
		columnm = load Columnm path(Columnm->PATH);
		bufferm = load Bufferm path(Bufferm->PATH);
		diskm = load Diskm path(Diskm->PATH);
		exec = load Exec path(Exec->PATH);
		look = load Look path(Look->PATH);
		timerm = load Timerm path(Timerm->PATH);
		fsys = load Fsys path(Fsys->PATH);
		xfidm = load Xfidm path(Xfidm->PATH);
		plumbmsg = load Plumbmsg Plumbmsg->PATH;
		editm = load Edit path(Edit->PATH);
		editlog = load Editlog path(Editlog->PATH);
		editcmd = load Editcmd path(Editcmd->PATH);
		styxaux = load Styxaux path(Styxaux->PATH);
		asyncio = load Asyncio path(Asyncio->PATH);
		docview = load Docview path(Docview->PATH);

		mods := ref Dat->Mods(sys, bufio, drawm, styx, styxaux,
						xenith, gui, graph, dat, framem,
						utils, regx, scrl,
						textm, filem, windowm, rowm, columnm,
						bufferm, diskm, exec, look, timerm,
						fsys, xfidm, plumbmsg, editm, editlog, editcmd,
						asyncio, docview);
	
		styx->init();
		styxaux->init();
	
		utils->init(mods);
		gui->init(mods);
		graph->init(mods);
		dat->init(mods);
		framem->init(mods);
		setscale();	# with the display, before anything opens a font
		regx->init(mods);
		scrl->init(mods);
		textm->init(mods);
		filem->init(mods);
		windowm->init(mods);
		rowm->init(mods);
		columnm->init(mods);
		bufferm->init(mods);
		diskm->init(mods);
		exec->init(mods);
		look->init(mods);
		timerm->init(mods);
		fsys->init(mods);
		xfidm->init(mods);
		editm->init(mods);
		editlog->init(mods);
		editcmd->init(mods);
		asyncio->init(mods);
		docview->init(mods);
		docevc = docview->events();

		utils->debuginit();
	
	
		main(argl);
	}
#	exception{
#		* =>
#			sys->fprint(sys->fildes(2), "xenith: fatal: %s\n", utils->getexc());
#			sys->print("xenith: fatal: %s\n", utils->getexc());
#			shutdown("error");
#	}
}

timing(s : string)
{
	thistime := sys->millisec();
	sys->fprint(tfd, "%s	%d\n", s, thistime-lasttime);
	lasttime = thistime;
}

path(p : string) : string
{
	if (RELEASECOPY)
		return p;
	else {
		# inlined strrchr since not loaded yet
		 for (n := len p - 1; n >= 0; n--)
			if (p[n] == '/')
				break;
		 if (n >= 0)
			p = p[n+1:];
		 return "/usr/jrf/xenith/" + p;
	}
}

waitpid0, waitpid1 : int;
mainpid : int;

fontcache : array of ref Reffont;
nfontcache : int;
reffonts : array of ref Reffont;
# Go and Go Mono (Bigelow & Holmes), a matched pair: the same x-height,
# so Font switches face without changing apparent size. 14 pixels to the
# em puts the x-height at about 0.17 degrees on a laptop: above the
# critical print size of readers into their late sixties, with a margin
# for light text on dark (docs/THEME-RESEARCH.md). 16 and 18 are built
# for greater distances.
deffontnames := array[2] of {
	"/fonts/combined/go.14.font",
	"/fonts/combined/gomono.14.font",
};

# Theme definitions: (env-var-suffix, color-value)
# Color values: hex "#RRGGBB" (UPPERCASE!), mixed "#RRGGBB/#RRGGBB", or named

themename : string;	# -t: this session's own theme, not the system's
pinned : int;		# a -t theme: the system's switches do not apply
themenow : string;		# the theme in use ("" for acme's colours)
lucitheme : Lucitheme;

command : ref Command;

WPERCOL : con 8;

NSnarf : con 32;
snarfrune : ref Dat->Astring;

main(argl : list of string)
{
	i, ac : int;
	loadfile : string;
	p : int;
	c : ref Column;
	arg : ref Arg;
	ncol : int;

	ncol = -1;

	mainpid = sys->pctl(0, nil);
	recoverlock = chan[1] of int;
	loadfile = nil;
	fontnames = array[2] of string;
	fontnames[0:] = deffontnames[0:2];
	f := utils->getenv("xenith-font");
	if (f != nil)
		fontnames[0] = f;
	f = utils->getenv("xenith-Font");
	if (f != nil)
		fontnames[1] = f;
	arg = arginit(argl);
	while(ac = argopt(arg)) case(ac){
	'a' =>
		dat->globalautoindent = TRUE;
	'b' =>
		dat->bartflag = TRUE;
	'w' =>
		dat->globalwrapword = TRUE;
	'c' =>
		ncol = int argf(arg);
	'f' =>
		fontnames[0] = argf(arg);
	'F' =>
		fontnames[1] = argf(arg);
	'l' =>
		loadfile = argf(arg);
	't' =>
		themename = argf(arg);
	'E' =>
		embedded = 1;
	}

	dat->home = utils->getenv("home");
	if (dat->home == nil)
		dat->home = utils->gethome(utils->getuser());
	ts := utils->getenv("tabstop");
	if (ts != nil)
		maxtab = int ts;
	if (maxtab <= 0)
		maxtab = 4;
	snarfrune = utils->stralloc(NSnarf);
	sys->pctl(Sys->FORKNS|Sys->FORKENV, nil);
	utils->setenv("font", fontnames[0]);
	sys->bind("/xenith/dis", "/dis", Sys->MBEFORE);
	wdir = workdir->init();
	if (wdir == nil)
		wdir = ".";
	workdir = nil;

	graph->binit();
	font = Font.open(display, fontnames[0]);
	if(font == nil){
		fontnames[0] = deffontnames[0];
		font = Font.open(display, fontnames[0]);
		if (font == nil) {
			warning(nil, sprint("can't open font file %s: %r\n", fontnames[0]));
			return;
		}
	}
	reffont = ref Reffont;
	reffont.r = Ref.init();
	reffont.f = font;
	reffonts = array[2] of ref Reffont;
	reffonts[0] = reffont;
	reffont.r.inc();	# one to hold up 'font' variable 
	reffont.r.inc();	# one to hold up reffonts[0] 
	fontcache = array[1] of ref Reffont;
	nfontcache = 1;
	fontcache[0] = reffont;

	colinit();
	lucitheme = load Lucitheme Lucitheme->PATH;
	pinned = themename != nil;
	if(!pinned && lucitheme != nil)
		themename = lucitheme->current();
	if((e := usetheme(themename)) != nil)
		warning(nil, e + "\n");
	iconinit();
	timerm->timerinit();
	regx->rxinit();

	# Buffered channels to prevent spawned commands from blocking on sends
	cwait = chan[16] of string;
	ccommand = chan[8] of ref Command;
	ckill = chan[4] of string;
	cxfidalloc = chan of ref Xfid;  # Keep unbuffered - synchronous allocation
	cxfidfree = chan[8] of ref Xfid;
	cerr = chan[32] of string;
	ccons = chan[64] of ref ConsMsg;
	cplumb = chan[8] of ref Msg;
	cedit = chan[1] of int;

	gui->spawnprocs();
	# spawn keyboardproc();
	# spawn mouseproc();
	sync := chan of int;
	spawn waitproc(sys->pctl(0, nil), sync);
	<- sync;

	fsys->fsysinit();
	dat->disk = (dat->disk).init();
	row = rowm->newrow();
	if(loadfile != nil) {
		row.qlock.lock();	# tasks->procs now 
		row.loadx(loadfile, TRUE);
		row.qlock.unlock();
	}
	else{
		row.init(mainwin.clipr);
		# one column where two would be under 40 characters each (a phone)
		defcol := 2;
		if(mainwin.clipr.dx() < 80*font.width("0"))
			defcol = 1;
		if(ncol < 0){
			if(arg.av == nil)
				ncol = defcol;
			else{
				ncol = (len arg.av+(WPERCOL-1))/WPERCOL;
				if(ncol < defcol)
					ncol = defcol;
			}
		}
		if(ncol == 0)
			ncol = defcol;
		for(i=0; i<ncol; i++){
			c = row.add(nil, -1);
			if(c==nil && i==0)
				error("initializing columns");
		}
		c = row.col[row.ncol-1];
		if(arg.av == nil)
			readfile(c, wdir);
		else
			i = 0;
			for( ; arg.av != nil; arg.av = tl arg.av){
				filen := hd arg.av;
				p = utils->strrchr(filen, '/');
				if((p>=0 && filen[p:] == "/guide") || i/WPERCOL>=row.ncol)
					readfile(c, filen);
				else
					readfile(row.col[i/WPERCOL], filen);
				i++;
			}
	}
	bflush();

	spawn keyboardtask();
	spawn mousetask();
	spawn waittask();
	if(!pinned && lucitheme != nil)
		spawn themewatcher();
	spawn xfidalloctask();
	# Run the plumber inside acme, so plumber can start acme clients,
	# unless one is already serving an edit port (Lucifer's boot, xen)
	(ok, nil) := sys->stat("/chan/plumb.edit");
	if(ok < 0)
		spawn exec->run(nil, "{bind -bc '#splumber' /chan; plumber > /tmp/plumb.log >[2=1]&}", nil, 0, TRUE, nil, nil, FALSE);
	spawn plumbproc();

	# notify(shutdown);
	# waitc := chan of int;
	# <-waitc;
	# killprocs();
	exit;
}

readfile(c : ref Column, s : string)
{
	w : ref Window;
	r : string;
	nr : int;

	w = c.add(nil, nil, -1);
	(r, nr) = look->cleanname(s, len s);
	w.setname(r, nr);
	# a PDF or an image is shown as the document it is, as a file
	# opened any other way is
	if((k := docview->kind(r)) != nil && k.class == Docreg->Binary){
		docview->open(w, r, k);
		w.tag.setselect(w.tag.file.buf.nc, w.tag.file.buf.nc);
		return;
	}
	w.body.loadx(0, s, 1);
	w.body.file.mod = FALSE;
	w.dirty = FALSE;
	w.settag();
	scrl->scrdraw(w.body);
	w.tag.setselect(w.tag.file.buf.nc, w.tag.file.buf.nc);
}

oknotes := array[6] of {
	"delete",
	"hangup",
	"kill",
	"exit",
	"error",
	nil
};

dumping : int;

shutdown(msg : string)
{
	i : int;

	# notify(nil);
	# kept where Dump's own file is not overwritten: this replaced the
	# session the user last dumped
	if(!dumping && msg != "kill" && msg != "exit" && row != nil){
		dumping = TRUE;
		if((m := rescue()) != nil)
			sys->fprint(sys->fildes(2), "xenith: %s\n", m);
	}
	for(i=0; oknotes[i] != nil; i++)
		if(utils->strncmp(oknotes[i], msg, len oknotes[i]) == 0)
			leave();
	# killprocs();
	sys->fprint(sys->fildes(2), "xenith: %s\n", msg);
	sys->print("xenith: %s\n", msg);
	# exit;
}

xenithexit(err: string)
{
	if(err != nil)
		shutdown(err);
	leave();
}

# Close the window too: killing the processes alone left it on the
# screen, drawn and dead
leave()
{
	graph->cursorswitch(nil);
	if (plumbed)
		plumbmsg->shutdown();
	if (embedded) {
		# Running inside lucifer's presentation zone.
		# Signal preswmloop via wmsrv so it immediately removes the tab — without
		# this, the ghost tab persists until GC collects the gui module (which holds
		# the wmclient fd open while xenith's background goroutines are still alive).
		# (gui->killwins() exits too, but it is for a xenith with a
		# window of its own.)
		gui->signalclose();
		exit;
	}
	killprocs();
	gui->killwins();
	exit;
}

killprocs()
{
	c : ref Command;
	kill := "kill";
	thispid := sys->pctl(0, nil);
	fsys->fsysclose();

	postnote(PNPROC, thispid, mousepid, kill);
	postnote(PNPROC, thispid, keyboardpid, kill);
	postnote(PNPROC, thispid, timerpid, kill);
	postnote(PNPROC, thispid, waitpid0, kill);
	postnote(PNPROC, thispid, waitpid1, kill);
	postnote(PNPROC, thispid, fsyspid, kill);
	postnote(PNPROC, thispid, mainpid, kill);
	postnote(PNPROC, thispid, keytid, kill);
	postnote(PNPROC, thispid, mousetid, kill);
	postnote(PNPROC, thispid, waittid, kill);
	postnote(PNPROC, thispid, xfidalloctid, kill);
	# postnote(PNPROC, thispid, lockpid, kill);
	postnote(PNPROC, thispid, plumbpid, kill);

	# draw(mainwin, mainwin.r, white, nil, mainwin.r.min);

	for(c=command; c != nil; c=c.next)
		postnote(PNGROUP, thispid, c.pid, "kill");

	xfidm->xfidkill();
}

keytid : int;
mousetid : int;
waittid : int;
xfidalloctid : int;

keyboardtask()
{
	r : int;
	timer : ref Timer;
	null : ref Timer;
	t : ref Text;

	{
		keytid = sys->pctl(0, nil);
		recovering();
		null = ref Timer;
		null.c = chan of int;
		timer = null;
		typetext = nil;
		for(;;){
			{
			alt{
			<-(timer.c) =>
				timerm->timerstop(timer);
				# the tag's typing committed, the row held as for any
				# change to a window (a commit renames it and redraws
				# the tag), and only while the tag is still there
				row.qlock.lock();
				t = typetext;
				if(t!=nil && t.what==Tag && t.file!=nil && t.w!=nil && t.w.col!=nil && !t.w.qlock.locked()){
					t.w.lock('K');
					t.w.commit(t);
					t.w.unlock();
					bflush();
				}
				row.qlock.unlock();
				timer = null;
			r = <-ckeyboard =>
				gotkey := 1;
				while (gotkey) {
					t = row.typex(r, mouse.xy);	# sets typetext
					if(timer != null)
						spawn timerm->timerwaittask(timer);
					if(t!=nil && t.what==Tag)
						timer = timerm->timerstart(500);
					else
						timer = null;
					alt {
						r = <- ckeyboard =>
							gotkey = 1;	# do this case again
						* =>
							gotkey = 0;
					}
					bflush();
				}
			}
			}
			exception{
				* =>
					taskrecover("keyboard", utils->getexc());
			}
		}
	}
	exception e{
		* =>
			shutdown(utils->getexc());
			raise e;
			# xenithexit(nil);
	}
}

mousetask()
{
	t, argt : ref Text;
	but, ok : int;
	q0, q1 : int;
	w : ref Window;
	m : ref Msg;

	{
		mousetid = sys->pctl(0, nil);
		recovering();
		sync := chan of int;
		spawn waitproc(mousetid, sync);
		<- sync;
		for(;;){
			{
			alt{
			*mouse = *<-dat->cmouse =>
				row.qlock.lock();
				if (mouse.buttons & M_QUIT) {
					if (row.clean(TRUE))
						xenithexit(nil);
					# shutdown("kill");
					row.qlock.unlock();
					break;
				}
				if (mouse.buttons & M_HELP) {
					warning(nil, "no help provided (yet)");	# changes the row: held
					bflush();
					row.qlock.unlock();
					break;
				}
				if(mouse.buttons & M_RESIZE){
					# the row held throughout: let go while the screen
					# was cleared and the scroll bars' image made again,
					# a client's write drew a window, with the old
					# image, where the new layout was being put
					draw(mainwin, mainwin.r, bgcol, nil, mainwin.r.min);
					scrl->scrresize();
					row.reshape(mainwin.clipr);
					row.qlock.unlock();
					bflush();
					break;
				}
				# a scroll under way follows the pointer wherever it
				# goes and ends when its button is let go, over text or
				# not: its end was looked for only below, past the
				# returns for no text and no buttons, so it never came,
				# and the next click of that button scrolled the old
				# window again
				if(scrollstate != nil && scrollstate.active){
					st := scrollstate.t;
					if(!(mouse.buttons & (1<<(scrollstate.but-1))))
						scrl->scrollend();
					else if(st == nil || st.file == nil || st.w == nil || st.w.col == nil)
						scrl->scrollend();	# its window went (Del, Delcol, a client's del)
					else{
						# the window locked as when the scroll began: a
						# client reading it holds the window, not the row
						st.w.lock('M');
						scrl->scrollupdate();
						st.w.unlock();
					}
					bflush();
					row.qlock.unlock();
					break;
				}
				t = row.which(mouse.xy);
				if(t!=mousetext && mousetext!=nil && mousetext.w!=nil){
					mousetext.w.lock('M');
					mousetext.eq0 = ~0;
					mousetext.w.commit(mousetext);
					mousetext.w.unlock();
				}
				mousetext = t;
				# Focus-follows-mouse: update active window/column when mouse enters
				if(t != nil){
					if(t.w != nil)
						dat->activewin = t.w;
					if(t.col != nil)
						activecol = t.col;
				}
				if(t == nil) {
					bflush();
					row.qlock.unlock();
					break;
				}
				w = t.w;
				if(t==nil || mouse.buttons==0) {
					bflush();
					row.qlock.unlock();
					break;
				}
				if(w != nil)
					w.body.file.curtext = w.body;
				but = 0;
				if(mouse.buttons == 1)
					but = 1;
				else if(mouse.buttons == 2)
					but = 2;
				else if(mouse.buttons == 4)
					but = 3;
				barttext = t;
				if(t.what==Body && mouse.xy.in(t.scrollr)){
					if(w != nil && docview->shown(w)){
						# a document's scroll bar, as acme's: 1 back
						# and 3 on by the distance from its top, 2 to
						# that point in the document, following the
						# mouse while it is held, as a text's does
						if(mouse.buttons & (8|16))
							docview->wheel(w, mouse.buttons);
						else if(but){
							docview->scrollclick(w, but, mouse.xy.y);
							y := mouse.xy.y;
							while(mouse.buttons){
								bflush();
								frgetmouse();
								if(but == 2 && (mouse.buttons & 2) && mouse.xy.y != y){
									y = mouse.xy.y;
									docview->scrollclick(w, 2, y);
								}
							}
						}
						bflush();
						row.qlock.unlock();
						break;
					}
					if(but){
						# Start non-blocking scroll
						w.lock('M');
						t.eq0 = ~0;
						scrl->scrollstart(t, but);
						# Do first update immediately
						scrl->scrollupdate();
						w.unlock();
					} else if(mouse.buttons & (8|16)){
						# Scroll wheel on scrollbar - Acme-style variable speed
						# Near top = slow (1 line), near bottom = fast (10 lines)
						h := t.scrollr.max.y - t.scrollr.min.y;
						if(h > 0){
							# Use integer math: nlines = 1 + (offset * 9) / h
							offset := mouse.xy.y - t.scrollr.min.y;
							nlines := 1 + (offset * 9) / h;
							if(nlines < 1) nlines = 1;
							if(nlines > 10) nlines = 10;
							if(mouse.buttons & 8)
								but = Dat->Kscrollup;
							else
								but = Dat->Kscrolldown;
							w.lock('M');
							t.eq0 = ~0;
							i := 0;
							while(i < nlines){
								t.typex(but, 0);
								i++;
							}
							w.unlock();
						}
					}
					bflush();
					row.qlock.unlock();
					break;
				}

# Scroll wheel - scroll window body from anywhere in window
				if(w != nil && (mouse.buttons &(8|16))){
					if(docview->shown(w)){
						docview->wheel(w, mouse.buttons);
						bflush();
						row.qlock.unlock();
						break;
					}
					if(mouse.buttons & 8)
						but = Dat->Kscrollup;
					else
						but = Dat->Kscrolldown;
					w.lock('M');
					w.body.eq0 = ~0;
					w.body.typex(but, 0);
					w.unlock();
					bflush();
					row.qlock.unlock();
					break;
				}
				if(mouse.xy.in(t.scrollr)){
					if(but){
						if(t.what == Columntag)
							row.dragcol(t.col);
						else if(t.what == Tag){
							t.col.dragwin(t.w, but);
							if(t.w != nil)
								barttext = t.w.body;
						}
						if(t.col != nil)
							activecol = t.col;
					}
					bflush();
					row.qlock.unlock();
					break;
				}
				if(mouse.buttons){
					if(w != nil)
						w.lock('M');
					t.eq0 = ~0;
					if(w != nil)
						w.commit(t);
					else
						t.commit(TRUE);
					if(mouse.buttons & 1){
						if(w != nil && docview->shown(w) && t.what == Body){
							# the document dragged (grab and pan), or
							# clicked: a page's click, a word selected
							docview->button1(w);
						} else {
							t.select(0);
							if(w != nil)
								w.settag();
							argtext = t;
							seltext = t;
							if(t.col != nil)
								activecol = t.col;	# button 1 only
							if(t.w != nil && t == t.w.body)
								dat->activewin = t.w;
						}
					}else if(mouse.buttons & 2){
						if(w != nil && docview->shown(w) && t.what == Body){
							# the word there executed
							(word, ok) := docview->button2(w);
							if(ok)
								exec->executeword(t, word);
						} else {
							(ok, argt, q0, q1) = t.select2(q0, q1);
							if(ok)
								exec->execute(t, q0, q1, FALSE, argt);
						}
					}else if(mouse.buttons & 4){
						if(w != nil && docview->shown(w) && t.what == Body){
							# the link there followed, or the word
							# looked at; a page browsed's click
							(u, word) := docview->button3(w);
							if(u != nil)
								look->openlink(u);
							else if(word != nil)
								look->lookword(w, word);
						} else {
							(ok, q0, q1) = t.select3(q0, q1);
							if(ok){
								{
									look->look3(t, q0, q1, FALSE);
								}
							exception{
								* =>
									warning(nil, "look3: " + utils->getexc() + "\n");
							}
							}
						}
					}
					if(w != nil)
						w.unlock();
					bflush();
					row.qlock.unlock();
					break;
				}
			m = <- cplumb =>
				# a file opened for the plumber changes the row as a
				# click does, so it holds the row as a click does: this
				# runs beside the 9P server's procs (acme's threads
				# never ran at once; these do)
				row.qlock.lock();
				if (m.kind == "text") {
					attrs := plumbmsg->string2attrs(m.attr);
					(found, act) := plumbmsg->lookup(attrs, "action");
					{
						if (!found || act == nil || act == "showfile")
							look->plumblook(m);
						else if (act == "showdata")
							look->plumbshow(m);
					}
					exception{
						* =>
							warning(nil, "plumb: " + utils->getexc() + "\n");
					}
				}
				bflush();
				row.qlock.unlock();
			dev := <-docevc =>
				# a document's work, done off the main loop (docview(2))
				row.qlock.lock();
				docview->handle(dev);
				bflush();
				row.qlock.unlock();
			amsg := <-casync =>
				# Handle async I/O results
				pick msg := amsg {
					Chunk =>
						# Future: insert chunk into file
						row.qlock.lock();
						row.qlock.unlock();
					Progress =>
						# Future: show progress indicator
						;
					Complete =>
						row.qlock.lock();
						if(msg.err != nil)
							warning(nil, sprint("async read: %s\n", msg.err));
						row.qlock.unlock();
					Error =>
						row.qlock.lock();
						warning(nil, sprint("async read error: %s\n", msg.err));
						row.qlock.unlock();
					TextData =>
						# Insert text chunk into file buffer
						row.qlock.lock();
						if(msg.err != nil) {
							warning(nil, sprint("text load: %s\n", msg.err));
						} else {
							w := look->lookid(msg.winid, 0);
							# the window's own load, still under way: a
							# chunk of one cancelled (Get, the load
							# finished at once by an edit) is still on
							# its way, and went into the new text
							op := asyncload(w, msg.opid);
							if(op != nil && w.col != nil && w.body.file != nil) {
								# put after what came before it: where the
								# window's count says, kept by this side
								w.body.file.buf.insert(op.q0 + op.nrunes, msg.data, len msg.data);
								op.nrunes += len msg.data;
								op.nbytes = msg.nbytes;
								# Fill frame to show content as it loads
								t := w.body;
								t.fill();
								scrl->scrdraw(t);
							}
						}
						row.qlock.unlock();
					TextComplete =>
						# Mark file as fully loaded
						row.qlock.lock();
						w := look->lookid(msg.winid, 0);
						if(asyncload(w, msg.opid) == nil)
							;	# a load cancelled or finished at once
						else if(msg.err != nil) {
							# done with, so that nothing waits on it
							w.asyncload = nil;
							w.body.file.unread = 0;
							warning(nil, sprint("text load: %s\n", msg.err));
						} else {
							if(w.col != nil) {
								w.body.file.unread = 0;
								w.dirty = FALSE;
								w.asyncload = nil;
								w.settag();
								# Ensure frame is fully populated and displayed
								w.body.fill();
								scrl->scrdraw(w.body);
								# a source document shown of it set
								# again, all of it here now (get)
								docview->edited(w);
							}
						}
						row.qlock.unlock();
					DirEntry =>
						# Add directory entry to window's list
						row.qlock.lock();
						w := look->lookid(msg.winid, 0);
						if(asyncload(w, msg.opid) != nil && w.col != nil && w.isdir) {
							# Add entry to dlp array
							dl := ref Dirlist(msg.name, 0);  # Width calculated later
							ndl := w.ndl + 1;
							odlp := w.dlp;
							w.dlp = array[ndl] of ref Dirlist;
							if(odlp != nil)
								w.dlp[0:] = odlp[0:w.ndl];
							w.dlp[ndl-1] = dl;
							w.ndl = ndl;
						}
						row.qlock.unlock();
					DirComplete =>
						# Finalize directory listing
						row.qlock.lock();
						if(msg.err != nil) {
							warning(nil, sprint("dir load: %s\n", msg.err));
						} else {
							w := look->lookid(msg.winid, 0);
							if(asyncload(w, msg.opid) != nil && w.col != nil && w.isdir) {
								w.body.file.unread = 0;
								w.asyncload = nil;
								# Sort and display directory entries
								textm->dirfinalize(w.body);
								w.settag();
								w.body.fill();
								scrl->scrdraw(w.body);
							}
						}
						row.qlock.unlock();
					SaveProgress =>
						# Update status during async file save (for future progress indicator)
						;
					SaveComplete =>
						# Finish async file save
						row.qlock.lock();
						w := look->lookid(msg.winid, 0);
						if(w != nil && w.col != nil && w.asyncsave != nil) {
							f := w.body.file;
							if(msg.err != nil) {
								warning(nil, sprint("save error: %s\n", msg.err));
							} else {
								# Update file metadata on success
								if(w.savename == f.name) {
									# Saved entire file to its own name
									(ok, d) := sys->stat(msg.path);
									if(ok >= 0) {
										f.qidpath = d.qid.path;
										f.dev = d.dev;
										f.mtime = msg.mtime;
									}
									# what was written is the text as it was at
									# Put: an edit made while it was written is
									# not saved. The seq alone missed a client's
									# with nomark set, and typing not committed,
									# and the window was shown saved when it was not
									unmarked := f.buf.nchange != w.savenchange;
									for(i := 0; i < f.ntext; i++)
										if(f.text[i].ncache > 0)
											unmarked = TRUE;
									dirty := f.seq != w.saveseq || unmarked;
									# a change no undo step holds: no step
									# brings back the text saved
									putseq := w.saveseq;
									if(unmarked)
										putseq = -1;
									f.mod = dirty;
									w.dirty = dirty;
									f.unread = FALSE;
									for(i = 0; i < f.ntext; i++) {
										f.text[i].w.putseq = putseq;
										f.text[i].w.dirty = dirty;
									}
								}
								w.settag();
							}
							w.asyncsave = nil;
							w.savename = nil;
						}
						row.qlock.unlock();
				}
				bflush();
			}
			}
			exception{
				* =>
					taskrecover("mouse", utils->getexc());
			}
		}
	}
	exception e {
		* =>
			shutdown(utils->getexc());
			raise e;
			# xenithexit(nil);
	}
}

# The procs whose exceptions are recovered (the mouse, keyboard and wait
# tasks, a 9P request's, an Edit's): an internal error in one raises, and
# it goes on
recoverers : list of int;
recoverlock : chan of int;

recovering()
{
	pid := sys->pctl(0, nil);
	recoverlock <-= 1;
	recoverers = pid :: recoverers;
	<-recoverlock;
}

# the caller's proc recovers no longer (it is ending)
norecover()
{
	pid := sys->pctl(0, nil);
	recoverlock <-= 1;
	l : list of int;
	for(r := recoverers; r != nil; r = tl r)
		if(hd r != pid)
			l = hd r :: l;
	recoverers = l;
	<-recoverlock;
}

# utils->error: an internal error, an assertion that failed. It exited
# Xenith, wherever it was, every unsaved window lost. In a proc that
# recovers it raises, and what has not been saved is kept as the proc
# recovers; elsewhere it is kept as Xenith exits.
internalerror(s : string)
{
	pid := sys->pctl(0, nil);
	if(pid == rescuer)	# a window that cannot be read: left out
		raise "xenith: "+s;
	# where it was, on the console (a log keeps it, and tools/xenith-fuzz
	# maps its lines to the source): the exception says only where it
	# was raised, which is here. Read by another proc while this one
	# waits: a proc's stack is not read while it runs
	sc := chan of string;
	spawn stackof(pid, sc);
	if((st := <-sc) != nil)
		sys->fprint(sys->fildes(2), "xenith: %s, from:\n%s", s, st);
	for(l := recoverers; l != nil; l = tl l)
		if(hd l == pid)
			raise "xenith: "+s;
	xenithexit("error");
}

stackof(pid : int, c : chan of string)
{
	s := "";
	if((fd := sys->open(sprint("#p/%d/stack", pid), Sys->OREAD)) != nil){
		b := array[16*1024] of byte;
		while((n := sys->read(fd, b, len b)) > 0)
			s += string b[0:n];
	}
	c <-= s;
}

errtimes : list of int;
rescuer : int;	# the proc keeping what has not been saved

# An exception recovered from, the row held: what has not been saved is
# kept first, as the state it left may be wrong; what to tell the user.
# Many in a minute (one raised again at every event) and Xenith exits,
# having kept it.
recovered(e : string) : string
{
	now := sys->millisec();
	n := 0;
	l : list of int;
	for(t := errtimes; t != nil; t = tl t)
		if(now-hd t < 60*1000){
			l = hd t :: l;
			n++;
		}
	errtimes = now :: l;
	m := rescue();
	# on the console too: a log keeps it (tools/xenith-fuzz looks there)
	sys->fprint(sys->fildes(2), "xenith: recovered from %s\n", e);
	if(m != nil)
		sys->fprint(sys->fildes(2), "xenith: %s\n", m);
	if(n >= 9){
		sys->fprint(sys->fildes(2), "xenith: %d exceptions in a minute, the last %s\n", n+1, e);
		xenithexit("error");
	}
	return m;
}

# What has not been saved kept where Xenith has gone wrong, in a file of
# its own (Dump's is the user's); what to tell the user, nil if there
# was nothing to keep. The row taken if it can be within a second: the
# proc holding it may be the one that went wrong, or wait on it.
rescue() : string
{
	if(row == nil || row.ncol == 0)
		return nil;
	got := 0;
	if(!row.qlock.held())
		for(i := 0; i < 20; i++){
			got = row.qlock.trylock();
			if(got)
				break;
			sys->sleep(50);
		}
	f := rescuefile();
	bad := -1;
	orescuer := rescuer;
	rescuer = sys->pctl(0, nil);
	{
		bad = row.rescue(f);
	}
	exception{
		* =>
			;
	}
	rescuer = orescuer;
	if(got)
		row.qlock.unlock();
	if(bad < 0)
		return sprint("unsaved work could not be kept: cannot write %s", f);
	s := sprint("unsaved work kept in %s (Load %s, or xenith -l %s)", f, f, f);
	if(bad > 0)
		s += sprint("; %d windows could not be read", bad);
	return s;
}

rescuefile() : string
{
	if(dat->home != nil)
		return dat->home+"/xenith.rescue";
	return "/tmp/xenith.rescue."+utils->getuser();
}

# An exception in the mouse, keyboard or wait task: the locks it holds
# let go, the fault reported, and the task carries on. It died holding the
# row, and every window froze with it, their unsaved text with them.
taskrecover(task : string, e : string)
{
	for(i := 0; i < row.ncol; i++){
		c := row.col[i];
		for(j := 0; j < c.nw; j++)
			if(c.w[j].qlock.held())
				c.w[j].unlock();
	}
	if(!row.qlock.held())
		row.qlock.lock();
	m := recovered(e);
	{
		warning(nil, sprint("xenith: %s: %s\n", task, e));
		if(m != nil)
			warning(nil, "xenith: "+m+"\n");
		bflush();
	}
	exception{
		* =>
			sys->fprint(sys->fildes(2), "xenith: %s: %s\n", task, e);
	}
	row.qlock.unlock();
}

# w's load in the background, if it is the operation opid
asyncload(w : ref Window, opid : int) : ref Asyncio->AsyncOp
{
	if(w == nil || w.asyncload == nil || w.asyncload.opid != opid)
		return nil;
	return w.asyncload;
}

# list of processes that have exited but we have not heard of yet
Pid : adt {
	pid : int;
	msg : string;
	next : cyclic ref Pid;
};

waittask()
{
	status : string;
	c, lc : ref Command;
	pid : int;
	found : int;
	cmd : string;
	err : string;
	t : ref Text;
	pids : ref Pid;

	waittid = sys->pctl(0, nil);
	recovering();
	command = nil;
	for(;;){
	{
		alt{
		err = <-cerr =>
			row.qlock.lock();
			warning(nil, err);
			err = nil;
			bflush();
			row.qlock.unlock();
			break;
		cmsg := <-ccons =>
			row.qlock.lock();
			warning(cmsg.md, cmsg.text);
			cmsg = nil;
			bflush();
			row.qlock.unlock();
			break;
		cmd = <-ckill =>
			found = FALSE;
			row.qlock.lock();	# warning changes the row
			for(c=command; c != nil; c=c.next){
				# -1 for blank 
				if(c.name[0:len c.name - 1] == cmd){
					if(postnote(PNGROUP, waittid, c.pid, "kill") < 0)
						warning(nil, sprint("kill %s: %r\n", cmd));
					found = TRUE;
				}
			}
			if(!found)
				warning(nil, sprint("Kill: no process %s\n", cmd));
			bflush();
			row.qlock.unlock();
			cmd = nil;
			break;
		status = <-cwait =>
			pid = int status;
			lc = nil;
			for(c=command; c != nil; c=c.next){
				if(c.pid == pid){
					if(lc != nil)
						lc.next = c.next;
					else
						command = c.next;
					break;
				}
				lc = c;
			}
			row.qlock.lock();
			t = row.tag;
			t.commit(TRUE);
			if(c == nil){
				# warning(nil, sprint("unknown child pid %d\n", pid));
				p := ref Pid;
				p.pid = pid;
				p.msg = status;
				p.next = pids;
				pids = p;
			}
			else{
				{
					if(look->search(t, c.name, len c.name)){
						t.delete(t.q0, t.q1, TRUE);
						t.setselect(0, 0);
					}
				}
				exception{
					* =>
						warning(nil, "search: " + utils->getexc() + "\n");
				}
				if(status[len status - 1] != ':')
					warning(c.md, sprint("%s\n", status));
				bflush();
			}
			row.qlock.unlock();
			if(c != nil){
				if(c.iseditcmd)
					cedit <- = 0;
				fsys->fsysdelid(c.md);
				c = nil;
			}
			break;
		c = <-ccommand =>
			# a command that has exited already (its wait came
			# first: alt takes either when both are ready) is done
			# with here, not listed; c was set nil for it and then
			# listed, a nil dereference
			lastp : ref Pid = nil;
			done := 0;
			for(p := pids; p != nil; p = p.next){
				if(p.pid == c.pid){
					if(lastp == nil)
						pids = p.next;
					else
						lastp.next = p.next;
					status = p.msg;
					if(status[len status - 1] != ':'){
						row.qlock.lock();
						warning(c.md, sprint("%s\n", status));
						bflush();
						row.qlock.unlock();
					}
					if(c.iseditcmd)
						cedit <- = 0;
					fsys->fsysdelid(c.md);
					done = 1;
					break;
				}
				lastp = p;
			}
			if(done){
				c = nil;
				break;
			}
			c.next = command;
			command = c;
			row.qlock.lock();
			t = row.tag;
			t.commit(TRUE);
			t.insert(0, c.name, len c.name, TRUE, 0);
			t.setselect(0, 0);
			bflush();
			row.qlock.unlock();
			break;
		}
	}
	exception{
		* =>
			# the row let go if a locked section raised this: caught
			# with the row held, it was kept, and every click and
			# request after waited for it for ever
			taskrecover("waittask", utils->getexc());
	}
	}
}

xfidalloctask()
{
	xfree, x : ref Xfid;

	xfidalloctid = sys->pctl(0, nil);
	xfree = nil;
	for(;;){
		alt{
		<-cxfidalloc =>
			x = xfree;
			if(x != nil)
				xfree = x.next;
			else{
				x = xfidm->newxfid();
				x.c = chan of int;
				spawn x.ctl();
			}
			cxfidalloc <-= x;
			break;
		x = <-cxfidfree =>
			x.next = xfree;
			xfree = x;
			break;
		}
	}
}

frgetmouse()
{
	bflush();
	*mouse = *<-dat->cmouse;
}

waitproc(pid : int, sync: chan of int)
{
	fd : ref Sys->FD;
	n : int;

	if (waitpid0 == 0)
		waitpid0 = sys->pctl(0, nil);
	else
		waitpid1 = sys->pctl(0, nil);
	sys->pctl(Sys->FORKFD, nil);
	# w := sprint("/prog/%d/wait", pid);
	w := sprint("#p/%d/wait", pid);
	fd = sys->open(w, Sys->OREAD);
	if (fd == nil)
		error("fd == nil in waitproc");
	sync <-= 0;
	buf := array[Sys->WAITLEN] of byte;
	status := "";
	for(;;){
		if ((n = sys->read(fd, buf, len buf))<0)
			error("bad read in waitproc");
		status = string buf[0:n];
		cwait <-= status;
	}
}

# With the display's own pixels on a Retina screen (the emu's
# INFERNODE_HIDPI, which tools/xen sets), $displayscale pixels make a
# point: draw the chrome that many times larger, and bind each reading
# face's larger build over its name (go.28.font over go.14.font at 2x;
# the styles Render sets with, go.bold.44.font over go.bold.22.font),
# so names keep their size, as the mobile boot does for its fonts. The
# draw device caches a font by name, so this must come before anything
# opens one.
#
# The scale may be fractional (1.25, 1.5 on a Wayland desktop): each
# name is bound to the build nearest its size times the scale, which
# for Go and Go Mono is built at 1.25x and 1.5x as well as 2x
# (tools/gen-text-fonts.py), and for the rest is the nearest there is.
# A bind takes the file its source names when it is made, so the
# sizes go in ascending order: each source is bound over only later.
setscale()
{
	s := real utils->getenv("displayscale");
	if(s < 1.1)
		return;
	if(s > 4.0)
		s = 4.0;
	sys->pctl(Sys->FORKNS, nil);	# the binds are Xenith's own
	dat->Scrollwid = scaled(dat->Scrollwid, s);
	dat->Scrollgap = scaled(dat->Scrollgap, s);
	dat->Border = scaled(dat->Border, s);
	dat->Mincolwid = scaled(dat->Mincolwid, s);
	framem->FRTICKW = scaled(framem->FRTICKW, s);
	text := list of {14, 16, 18};
	styled := list of {14, 16, 18, 22};
	for(f := list of {"go", "gomono", "serif"}; f != nil; f = tl f)
		bindnearest(hd f, text, s);
	for(f = list of {"go.medium", "go.bold", "go.italic", "go.bolditalic"}; f != nil; f = tl f)
		bindnearest(hd f, styled, s);
}

scaled(n: int, s: real): int
{
	return int (real n * s + 0.5);
}

# bind over face.z.font, for each z, the face's build nearest z*s
bindnearest(face: string, sizes: list of int, s: real)
{
	for(; sizes != nil; sizes = tl sizes){
		z := hd sizes;
		want := real z * s;
		r := int (want + 0.5);
		best := 0;
		# outward from the size wanted, while nearer it than z itself
		for(k := 0; best == 0 && real k < want - real z; k++){
			bestd := 0.0;
			for(c := list of {r-k, r+k}; c != nil; c = tl c){
				if(hd c <= z)
					continue;
				d := real hd c - want;
				if(d < 0.0)
					d = -d;
				if(best != 0 && d >= bestd)
					continue;
				(ok, nil) := sys->stat(sprint("/fonts/combined/%s.%d.font", face, hd c));
				if(ok >= 0){
					best = hd c;
					bestd = d;
				}
			}
		}
		if(best != 0)
			sys->bind(sprint("/fonts/combined/%s.%d.font", face, best),
				sprint("/fonts/combined/%s.%d.font", face, z), Sys->MREPL);
	}
}

get(fix : int, save : int, setfont : int, name : string) : ref Reffont
{
	r : ref Reffont;
	f : ref Font;
	i : int;

	r = nil;
	if(name == nil){
		name = fontnames[fix];
		r = reffonts[fix];
	}
	if(r == nil){
		for(i=0; i<nfontcache; i++)
			if(name ==  fontcache[i].f.name){
				r = fontcache[i];
				break;
			}
		if (i >= nfontcache) {
			f = Font.open(display, name);
			if(f == nil){
				warning(nil, sprint("can't open font file %s: %r\n", name));
				return nil;
			}
			r = ref Reffont;
			r.r = Ref.init();
			r.f = f;
			ofc := fontcache;
			fontcache = array[nfontcache+1] of ref Reffont;
			fontcache[0:] = ofc[0:nfontcache];
			ofc = nil;
			fontcache[nfontcache++] = r;
		}
	}
	if(save){
		r.r.inc();
		if(reffonts[fix] != nil)
			reffonts[fix].close();
		reffonts[fix] = r;
		fontnames[fix] = name;
	}
	if(setfont){
		reffont.f = r.f;
		r.r.inc();
		reffonts[0].close();
		font = r.f;
		reffonts[0] = r;
		r.r.inc();
		iconinit();
	}
	r.r.inc();
	return r;
}

close(r : ref Reffont)
{
	i : int;

	if(r.r.dec() == 0){
		for(i=0; i<nfontcache; i++)
			if(r == fontcache[i])
				break;
		if(i >= nfontcache)
			warning(nil, "internal error: can't find font in cache\n");
		else{
			fontcache[i:] = fontcache[i+1:nfontcache];
			nfontcache--;
		}
		r.f = nil;
		r = nil;
	}
}

arrowbits := array[64] of {
	 byte 16rFF, byte 16rE0, byte 16rFF, byte 16rE0,
	 byte 16rFF, byte 16rC0, byte 16rFF, byte 16r00,
	 byte 16rFF, byte 16r00, byte 16rFF, byte 16r80,
	 byte 16rFF, byte 16rC0, byte 16rFF, byte 16rE0,
	 byte 16rE7, byte 16rF0, byte 16rE3, byte 16rF8,
	 byte 16rC1, byte 16rFC, byte 16r00, byte 16rFE,
	 byte 16r00, byte 16r7F, byte 16r00, byte 16r3E,
	 byte 16r00, byte 16r1C, byte 16r00, byte 16r08,

	 byte 16r00, byte 16r00, byte 16r7F, byte 16rC0,
	 byte 16r7F, byte 16r00, byte 16r7C, byte 16r00,
	 byte 16r7E, byte 16r00, byte 16r7F, byte 16r00,
	 byte 16r6F, byte 16r80, byte 16r67, byte 16rC0,
	 byte 16r43, byte 16rE0, byte 16r41, byte 16rF0,
	 byte 16r00, byte 16rF8, byte 16r00, byte 16r7C,
	 byte 16r00, byte 16r3E, byte 16r00, byte 16r1C,
	 byte 16r00, byte 16r08, byte 16r00, byte 16r00,
};

# outer boundary of width 1 is white
# next  boundary of width 3 is black
# next  boundary of width 1 is white
# inner boundary of width 4 is transparent
boxbits := array[64] of {
	 byte 16rFF, byte 16rFF, byte 16rFF, byte 16rFF, 
	 byte 16rFF, byte 16rFF, byte 16rFF, byte 16rFF,
	 byte 16rFF, byte 16rFF, byte 16rF8, byte 16r1F,
	 byte 16rF8, byte 16r1F, byte 16rF8, byte 16r1F,
	 byte 16rF8, byte 16r1F, byte 16rF8, byte 16r1F,
	 byte 16rF8, byte 16r1F, byte 16rFF, byte 16rFF,
	 byte 16rFF, byte 16rFF, byte 16rFF, byte 16rFF,
	 byte 16rFF, byte 16rFF, byte 16rFF, byte 16rFF,


	 byte 16r00, byte 16r00, byte 16r7F, byte 16rFE,
	 byte 16r7F, byte 16rFE, byte 16r7F, byte 16rFE,
	 byte 16r70, byte 16r0E, byte 16r70, byte 16r0E,
	 byte 16r70, byte 16r0E, byte 16r70, byte 16r0E,
	 byte 16r70, byte 16r0E, byte 16r70, byte 16r0E,
	 byte 16r70, byte 16r0E, byte 16r70, byte 16r0E,
	 byte 16r7F, byte 16rFE, byte 16r7F, byte 16rFE,
	 byte 16r7F, byte 16rFE, byte 16r00, byte 16r00,
};

colinit()
{
	tagcols = array[NCOL] of ref Draw->Image;
	textcols = array[NCOL] of ref Draw->Image;
	acmecols();
}

# acme's own colours, for when there is no theme to be had
# (glenda, the theme, is these and Plan 9's others)
acmecols()
{
	tagcols[BACK] = display.colormix(Draw->Palebluegreen, Draw->White);
	tagcols[HIGH] = display.color(Draw->Palegreygreen);
	tagcols[BORD] = display.color(Draw->Purpleblue);
	tagcols[TEXT] = black;
	tagcols[HTEXT] = black;
	textcols[BACK] = display.colormix(Draw->Paleyellow, Draw->White);
	textcols[HIGH] = display.color(Draw->Darkyellow);
	textcols[BORD] = display.color(Draw->Yellowgreen);
	textcols[TEXT] = black;
	textcols[HTEXT] = black;
	accentcol = display.color(Draw->Greyblue);

	but2col = display.rgb(16raa, 16r00, 16r00);
	but3col = display.rgb(16r00, 16r66, 16r00);
	but2colt = white;
	but3colt = white;
	modbutcol =  display.rgb(16r00, 16r00, 16r99);

	colbordercol = display.black;
	rowbordercol = display.black;
	bgcol = white;		# Default background for empty areas
}

# Xenith's colours from a theme's roles (lucitheme(2)): the body is the
# theme's editor, tags its header, button 1's selection the theme's
# selection (selbg, seltext; its menu highlight was taken for it, a
# menu's inverted colour), and the button 2/3/modified colours its red,
# green and yellow, with the text that reads on each. Elements are
# replaced, not the arrays.
palette(th : ref Lucitheme->Theme)
{
	textcols[BACK] = display.color(th.editbg);
	textcols[TEXT] = display.color(th.edittext);
	textcols[HIGH] = display.color(th.selbg);
	textcols[HTEXT] = display.color(th.seltext);
	textcols[BORD] = display.color(th.accent);
	tagcols[BACK] = display.color(th.header);
	tagcols[TEXT] = display.color(th.text);
	tagcols[HIGH] = display.color(th.selbg);
	tagcols[HTEXT] = display.color(th.seltext);
	tagcols[BORD] = display.color(th.accent);
	but2col = display.color(th.red);
	but2colt = display.color(lucitheme->readable(th.editbg, th.red));
	but3col = display.color(th.green);
	but3colt = display.color(lucitheme->readable(th.editbg, th.green));
	modbutcol = display.color(th.yellow);
	colbordercol = display.color(th.border);
	rowbordercol = display.color(th.border);
	bgcol = display.color(th.bg);
	accentcol = display.color(th.accent);
}

# Take the colours of the named theme; the xenith-* environment
# variables still override them, as acme-* do acme's.
usetheme(name : string) : string
{
	case name {
	"" =>
		acmecols();
	"plan9" or "acme" =>
		return usetheme("glenda");	# Plan 9's own colours
	"dark" or "catppuccin" or "mocha" =>
		return usetheme("xenith");	# the old -t names
	* =>
		th : ref Lucitheme->Theme;
		if(lucitheme != nil)
			th = lucitheme->loadtheme(name);
		if(th == nil){
			acmecols();
			usercolinit();
			themenow = "";
			return "no theme " + name;
		}
		palette(th);
		# a theme may set Xenith's colours one by one, by the
		# names the environment variables use (glenda does, to be
		# acme's exactly)
		for(l := lucitheme->entries(name); l != nil; l = tl l){
			(k, v) := hd l;
			xenithkey(k, v);
		}
	}
	usercolinit();
	themenow = name;
	return nil;
}

# One of Xenith's colours by its environment variable's name (see
# usercolinit), as a theme file gives it.
xenithkey(key : string, v : int)
{
	c := display.color(v);
	case key {
	"xenith-fg-text-0" =>	textcols[TEXT] = c;
	"xenith-bg-text-0" =>	textcols[BACK] = c;
	"xenith-fg-text-1" =>	textcols[HTEXT] = c;
	"xenith-bg-text-1" =>	textcols[HIGH] = c;
	"xenith-fg-text-2" =>	but2colt = c;
	"xenith-bg-text-2" =>	but2col = c;
	"xenith-fg-text-3" =>	but3colt = c;
	"xenith-bg-text-3" =>	but3col = c;
	"xenith-bord-text-0" =>	textcols[BORD] = c;
	"xenith-fg-tag-0" =>	tagcols[TEXT] = c;
	"xenith-bg-tag-0" =>	tagcols[BACK] = c;
	"xenith-fg-tag-1" =>	tagcols[HTEXT] = c;
	"xenith-bg-tag-1" =>	tagcols[HIGH] = c;
	"xenith-bord-tag-0" =>	tagcols[BORD] = c;
	"xenith-mod-but-0" =>	modbutcol = c;
	"xenith-bord-col-0" =>	colbordercol = c;
	"xenith-bord-row-0" =>	rowbordercol = c;
	"xenith-bg-col-0" =>	bgcol = c;
	}
}

# Redraw everything in the current colours; the caller holds the row.
recolour()
{
	iconinit();
	textcolours(row.tag, tagcols);
	for(i := 0; i < row.ncol; i++){
		c := row.col[i];
		textcolours(c.tag, tagcols);
		for(j := 0; j < c.nw; j++){
			textcolours(c.w[j].tag, tagcols);
			textcolours(c.w[j].body, textcols);
		}
	}
	draw(mainwin, mainwin.r, bgcol, nil, mainwin.r.min);
	scrl->scrresize();
	row.reshape(mainwin.clipr);
	bflush();
}

# a frame keeps its own copy of the colours it was made with
textcolours(t : ref Text, cols : array of ref Draw->Image)
{
	if(t == nil || t.frame == nil)
		return;
	for(i := 0; i < NCOL; i++)
		t.frame.cols[i] = cols[i];
	if(t.frame.tick != nil)
		framem->frinittick(t.frame);	# the tick is drawn in them
}

# Follow the system's theme, whoever switches it (lucitheme->watch).
themewatcher()
{
	c := lucitheme->watch();
	for(;;){
		name := <-c;
		row.qlock.lock();
		if(name != themenow && usetheme(name) == nil)
			recolour();
		row.qlock.unlock();
	}
}

# The Theme command (the caller holds the row): the named theme or,
# with none, the next installed one. A -t session changes only itself;
# otherwise this is the system's switch, which every watcher follows.
themecmd(name : string)
{
	if(lucitheme == nil){
		warning(nil, "Theme: no theme module\n");
		return;
	}
	if(name == nil){
		l := lucitheme->themes();
		if(l == nil)
			return;
		first := hd l;
		for(; l != nil; l = tl l)
			if(hd l == themenow)
				break;
		if(l == nil || tl l == nil)
			name = first;
		else
			name = hd tl l;
	}
	e : string;
	if(!pinned && (e = lucitheme->settheme(name)) != nil){
		warning(nil, "Theme: " + e + "\n");
		return;
	}
	if((e = usetheme(name)) != nil){
		warning(nil, "Theme: " + e + "\n");
		return;
	}
	recolour();
}

iconinit()
{
	r : Rect;

	if(button != nil)
		button = modbutton = colbutton = nil;

	r = ((0, 0), (dat->Scrollwid+2, font.height+1));
	button = balloc(r, mainwin.chans, Draw->White);
	draw(button, r, tagcols[BACK], nil, r.min);
	r.max.x -= 2;
	draw(button, r, tagcols[BORD], nil, (0, 0));   
	r = r.inset(2);
	draw(button, r, tagcols[BACK], nil, (0, 0));

	r = button.r;
	modbutton = balloc(r, mainwin.chans, Draw->White);
	draw(modbutton, r, tagcols[BACK], nil, r.min);
	r.max.x -= 2;
	draw(modbutton, r, tagcols[BORD], nil, (0, 0));
	r = r.inset(2);
	draw(modbutton, r, modbutcol, nil, (0, 0));	# was DMedblue

	r = button.r;
	# solid, as in Plan 9's acme (Inferno's left a strip of tag colour)
	colbutton = balloc(r, mainwin.chans, Draw->White);
	draw(colbutton, r, tagcols[BORD], nil, (0, 0));

	# the host's own pointer, as every other InferNode window has;
	# the box cursor is still Xenith's, for dragging columns and windows
	arrowcursor = nil;
	boxcursor = ref Cursor((-7, -7), (16, 32), boxbits);

	graph->cursorswitch(arrowcursor);
}

colrec : adt {
	name : string;
	image : ref Image;
};

coltab : array of colrec;

cinit() 
{
	coltab = array[6] of colrec;
	coltab[0].name = "yellow"; coltab[0].image = yellow;
	coltab[1].name = "green"; coltab[1].image = green;
	coltab[2].name = "red"; coltab[2].image = red;
	coltab[3].name = "blue"; coltab[3].image = blue;
	coltab[4].name = "black"; coltab[4].image = black;
	coltab[5].name = "white"; coltab[5].image = white;
}

col(s : string, n : int) : int
{
	d := 0;
	if (s[n] >= 'A' && s[n] <= 'F')
		d = ((s[n] - 'A' + 10)<<4);
	else
		d =  ((s[n]-'0') << 4);
	n++;
	if (s[n] >= 'A' && s[n] <= 'F')
		d |= (s[n] - 'A' + 10);
	else
		d |=  (s[n]-'0');
	
	return d;
}

rgb(s : string, n : int) : (int, int, int)
{
	return (col(s, n), col(s, n+2), col(s, n+4));
}
	
cenv(s : string, t : string, but : int, i : ref Image) : ref Image
{
	c := utils->getenv("xenith-" + s + "-" + t + "-" + string but);
	if (c == nil)
		c = utils->getenv("xenith-" + s + "-" + string but);
	if (c == nil && but != 0)
		c = utils->getenv("xenith-" + s);
	if(c != nil && c[0] == '\''){
		c = c[1:len c - 1];
	}
	if (c != nil) {
		if (c[0] == '#' && len c >= 7) {
			(r, g, b) := rgb(c, 1);
			cmap1 := (r<<24 | g <<16 | b << 8 | 16rff);
			if (len c >= 15 && c[7] == '/' && c[8] == '#') {
				(r, g, b) = rgb(c, 9);
				cmap2 :=(r<<24 | g <<16 | b << 8 | 16rff);
				return display.colormix(cmap1, cmap2);
			}
			return display.color(cmap1);
		}
		for (j := 0; j < len c; j++)
			if (c[j] >= 'A' && c[j] <= 'Z')
				c[j] += 'a'-'A';
		for (j = 0; j < len coltab; j++)
			if (c == coltab[j].name)
				return coltab[j].image;
	}
	return i;
}


usercolinit()
{
	cinit();
	textcols[TEXT] = cenv("fg", "text", 0, textcols[TEXT]);
	textcols[BACK] = cenv("bg", "text", 0, textcols[BACK]);
	textcols[HTEXT] = cenv("fg", "text", 1, textcols[HTEXT]);
	textcols[HIGH] = cenv("bg", "text", 1, textcols[HIGH]);
	but2colt= cenv("fg", "text", 2, but2colt);
	but2col = cenv("bg", "text", 2, but2col);
	but3colt = cenv("fg", "text", 3, but3colt);
	but3col = cenv("bg", "text", 3, but3col);
	modbutcol = cenv("mod", "but", 0, modbutcol);
	tagcols[TEXT] = cenv("fg", "tag", 0, tagcols[TEXT]);
	tagcols[BACK] = cenv("bg", "tag", 0, tagcols[BACK]);
	tagcols[HTEXT] = cenv("fg", "tag", 1, tagcols[HTEXT]);
	tagcols[HIGH] = cenv("bg", "tag", 1, tagcols[HIGH]);
	colbordercol = cenv("bord", "col", 0, colbordercol);
	rowbordercol = cenv("bord", "row", 0, rowbordercol);
	tagcols[BORD] = cenv("bord", "tag", 0, tagcols[BORD]);
	textcols[BORD] = cenv("bord", "text", 0, textcols[BORD]);
	bgcol = cenv("bg", "col", 0, bgcol);
}

getsnarf()
{
	# return;
	fd := sys->open("/chan/snarf", sys->OREAD);
	if(fd == nil)
		return;
	snarfbuf.reset();
	snarfbuf.loadx(0, fd);
}

putsnarf()
{
	n : int;

	# return;
	if(snarfbuf.nc == 0)
		return;
	fd := sys->open("/chan/snarf", sys->OWRITE);
	if(fd == nil)
		return;
  	for(i:=0; i<snarfbuf.nc; i+=n){
		n = snarfbuf.nc-i;
		if(n >= NSnarf)
			n = NSnarf;
		snarfbuf.read(i, snarfrune, 0, n);
		sys->fprint(fd, "%s", snarfrune.s[0:n]);
	}
}

plumbpid : int;

plumbproc()
{
	plumbpid = sys->pctl(0, nil);
	for(;;){
		while(plumbmsg->init(1, "edit", Dat->PLUMBSIZE) < 0){
			sys->sleep(2000);
		}
		plumbed = 1;
		for(;;){
			msg := Msg.recv();
			if(msg == nil){
				sys->print("Xenith: can't read /chan/plumb.edit: %r\n");
				plumbpid = 0;
				plumbed = 0;
				break;
			}
			if(msg.kind != "text"){
				sys->print("Xenith: can't interpret '%s' kind of message\n", msg.kind);
				continue;
			}
			# sys->print("msg %s\n", string msg.data);
			cplumb <-= msg;
		}
	}
}
