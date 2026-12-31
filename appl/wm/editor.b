implement Editor;

#
# wm/editor - Draw-based text editor with 9P interface
#
# A simple text editor with a Styx (9P) filesystem interface for
# programmatic access by Veltro agents and other tools.
#
# The 9P filesystem is mounted at /mnt/edit and bound to /edit, and
# posted as #seditor/fs (#seditor/fs.1 for a second editor) for those
# outside this name space: tools9p mounts it at /mnt/editor for the
# editor tool, and Lucifer's context zone opens files through it.
# Nothing is polled; event is a read that waits.
# The filesystem layout uses per-document directories to support
# future multi-document/split-view without protocol changes:
#
#   /edit/
#     ctl          Global control (open, new, quit)
#     index        List open documents
#     1/           Per-document directory
#       body       Read/write document text
#       ctl        Document control (save, saveas, goto, find, etc.)
#       event      Blocking read for editor events
#       addr       Cursor position (line col)
#
# Keyboard:
#   Type to insert text at cursor
#   Backspace    delete char before cursor
#   Delete       delete char at cursor
#   Enter        insert newline
#   Arrow keys   move cursor
#   Home/End     start/end of line
#   Ctrl-S       save (prompts for path if unnamed)
#   Ctrl-Q       quit
#   Ctrl-Z       undo last edit
#   Ctrl-Y       redo last undone edit
#   Ctrl-F       find (prompts in status bar)
#   Ctrl-G       find next
#   Ctrl-H       replace (prompts in status bar)
#   Ctrl-X       cut selection
#   Ctrl-C       copy selection
#   Ctrl-V       paste
#   Ctrl-A       select all
#   Ctrl-Home    go to top of file
#   Ctrl-End     go to end of file
#   Page Up/Down scroll by screenful
#
# Mouse:
#   Button 1     place cursor / select text
#   Double-click select word
#   Triple-click select line
#   Button 2     menu (undo, redo, cut, copy, paste, find, save, ...)
#   Button 3     plumb the word under it, or the selection
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include "tkclient.m";
	tkclient: Tkclient;

include "string.m";
	str: String;

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "post9p.m";
	post9p: Post9p;
	Post: import post9p;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;

include "lucitheme.m";

include "plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;

include "keyboard.m";

# Key codes: keyboard.h's, as the emulator and the native kernel send
# them.  They were X11 keysyms (16rFF52 for Up) from widget.m, which
# nothing sends since the Tk port: the arrows were typed as glyphs and
# Delete, which comes as DEL (16r7F), was typed as a character.
Khome:	con Keyboard->Home;
Kend:	con Keyboard->End;
Kup:	con Keyboard->Up;
Kdown:	con Keyboard->Down;
Kleft:	con Keyboard->Left;
Kright:	con Keyboard->Right;
Kpgup:	con Keyboard->Pgup;
Kpgdown:	con Keyboard->Pgdown;
Kdel:	con Keyboard->Del;
Kins:	con Keyboard->Ins;
Kbs:	con 8;
Kesc:	con 27;
DEL:	con 16r7F;

Editor: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Colors (fallback defaults; overridden by theme at runtime)
BG:	con int 16rFFFDF6FF;		# warm off-white background
FG:	con int 16r333333FF;		# dark text
CURSORCOL: con int 16r2266CCFF;	# blue cursor
SELCOL:	con int 16rB4D5FEFF;		# light blue selection
LNCOL:	con int 16rBBBBBBFF;		# line number color
DIRTYCOL: con int 16rCC4444FF;		# dirty indicator

# Dimensions
MARGIN: con 4;				# text margin
LNWIDTH: con 48;			# line number gutter width
TABSTOP: con 4;			# tab width in spaces

# Undo types
UndoInsert, UndoDelete, UndoReplace, UndoJoinLine, UndoSplitLine: con iota;
MAXUNDO: con 100;

Undo: adt {
	kind: int;
	line: int;
	col: int;
	text: string;	# what was put in, or taken out
	new: string;	# UndoReplace: what took text's place
};

# ---------- Document ADT ----------
# All per-document state is in Doc. Today there is one Doc;
# the per-document directory scheme (doc.id) supports future multi-doc.

Doc: adt {
	id:		int;
	lines:		array of string;
	nlines:		int;
	curline:	int;
	curcol:		int;
	topline:	int;
	dirty:		int;
	filepath:	string;

	# Selection
	selactive:	int;
	selstartline:	int;
	selstartcol:	int;
	selendline:	int;
	selendcol:	int;

	# Undo/Redo
	undostack:	array of ref Undo;
	undocount:	int;
	redostack:	array of ref Undo;
	redocount:	int;

	# Find
	searchstr:	string;
	findmode:	int;
	findbuf:	string;

	# Goto line
	gotomode:	int;
	gotobuf:	string;

	# Replace
	replacemode:	int;		# 0=off, 1=entering search, 2=entering replacement
	replacebuf:	string;
	replacefind:	string;		# search term for replace
	replacewith:	string;		# replacement text

	# Save as
	saveasmode:	int;
	saveasbuf:	string;

	# Snarf
	snarf:		string;

	# The name is another name space's (set with "remote" by a client
	# that does its own file I/O): shown, never read or written here.
	foreign:	int;
};

newdoc(id: int): ref Doc
{
	d := ref Doc;
	d.id = id;
	d.lines = array[1024] of string;
	d.lines[0] = "";
	d.nlines = 1;
	d.curline = 0;
	d.curcol = 0;
	d.topline = 0;
	d.dirty = 0;
	d.filepath = "";
	d.selactive = 0;
	d.selstartline = 0;
	d.selstartcol = 0;
	d.selendline = 0;
	d.selendcol = 0;
	d.undostack = array[MAXUNDO] of ref Undo;
	d.undocount = 0;
	d.redostack = array[MAXUNDO] of ref Undo;
	d.redocount = 0;
	d.searchstr = "";
	d.findmode = 0;
	d.findbuf = "";
	d.gotomode = 0;
	d.gotobuf = "";
	d.replacemode = 0;
	d.replacebuf = "";
	d.replacefind = "";
	d.replacewith = "";
	d.saveasmode = 0;
	d.saveasbuf = "";
	d.snarf = "";
	d.foreign = 0;
	return d;
}

# ---------- QID encoding ----------
# Path = (docid << 8) | filetype
# docid=0 for global files, docid>=1 for per-document files.

QSHIFT: con 8;

# File types within a document directory
Fdir, Fbody, Fctl, Fevent, Faddr: con iota;

# Global file types (docid=0)
Groot: con 0;		# root dir
Ggctl: con 1;		# global ctl
Gindex: con 2;		# index

mkqpath(docid, ftype: int): big
{
	return big ((docid << QSHIFT) | ftype);
}

qiddoc(path: big): int
{
	return (int path) >> QSHIFT;
}

qidfile(path: big): int
{
	return (int path) & 16rFF;
}

# ---------- 9P ↔ Editor communication ----------

Rgetbody, Rsetbody, Rgetaddr, Rsetaddr, Rdoctl, Rgetindex, Rgctl: con iota;

EditReq: adt {
	op:	int;
	docid:	int;
	data:	string;
	reply:	chan of string;
};

editreq: chan of ref EditReq;

# ---------- Tk host (global) ----------
top: ref Toplevel;
wmctl: chan of string;
actch: chan of string;
display: ref Display;
doc: ref Doc;
stderr: ref Sys->FD;
themech: chan of int;
vislines: int;		# visible rows in the text widget (for paging)
prompting: int;		# 1 while the status entry is shown

# Theme colours, resolved to #rrggbbff strings for Tk
c_bg:	string;
c_fg:	string;
c_sel:	string;
c_seltext:	string;
c_dim:	string;
c_cursor: string;

EDFONT: con "/fonts/combined/gomono.14.font";

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	str = load String String->PATH;
	stderr = sys->fildes(2);

	if(tk == nil || tkclient == nil) {
		sys->fprint(stderr, "edit: cannot load Tk: %r\n");
		raise "fail:cannot load Tk";
	}
	if(str == nil) {
		sys->fprint(stderr, "edit: cannot load String: %r\n");
		raise "fail:cannot load String";
	}

	sys->pctl(Sys->NEWPGRP, nil);
	plumbmsg = load Plumbmsg Plumbmsg->PATH;
	if(plumbmsg != nil && plumbmsg->init(1, nil, 0) < 0)
		plumbmsg = nil;
	tkclient->init();

	# Initialize document
	doc = newdoc(1);

	# Parse args
	argv = tl argv;
	if(argv != nil)
		doc.filepath = hd argv;

	# Start 9P server before creating window (so it's available immediately)
	editreq = chan of ref EditReq;
	spawn startfsys();

	# Create the Tk toplevel
	sys->sleep(100);
	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	(top, wmctl) = tkclient->toplevel(ctxt, "-width 640 -height 480", titlestr(), Tkclient->Appl);
	display = top.display;

	loadcolors();

	# Action channel for menu / prompt tokens
	actch = chan[16] of string;
	tk->namechan(top, actch, "act");

	buildui();

	# Load file if specified
	if(doc.filepath != "" && (err := loadfile(doc.filepath)) != nil) {
		sys->fprint(stderr, "edit: %s\n", err);
		doc.filepath = "";
		note = err;
	}

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	rendertext();

	# Write initial state so Veltro tool can read immediately after launch.
	# Without this, body/addr/index files don't exist until the first user
	# edit or ctl command, causing "editor read" to fail with "is edit running?".

	# Listen for live theme changes
	themech = chan[1] of int;
	spawn themelistener();

	for(;;) alt {
	c := <-wmctl or
	c = <-top.ctxt.ctl or
	# top.wreq carries Tk window requests (menu posts create their
	# window through here); a loop that never drains it leaves every
	# posted menu mapped-and-grabbing but windowless — invisible.
	c = <-top.wreq =>
		if(c == "exit" && !mayclose()){
			rendertext();
			tk->cmd(top, "update");
			continue;
		}
		tkclient->wmctl(top, c);
		if(c != nil && len c > 0 && c[0] == '!')
			rendertext();
	key := <-top.ctxt.kbd =>
		if(prompting) {
			# a click in the text takes the focus from the prompt
			tk->cmd(top, "focus .prompt");
			tk->keyboard(top, key);
		}
		else {
			handlekey(key);
			rendertext();
		}
	p := <-top.ctxt.ptr =>
		# Tk owns mouse positioning / selection natively; mirror the
		# resulting cursor and selection back into the document model.
		tk->pointer(top, *p);
		syncfromwidget();
		if(p.buttons)
			note = "";
		updatestatus();
	a := <-actch =>
		handleaction(a);
		tk->cmd(top, "update");	# Tk repaints only after what it delivers
	req := <-editreq =>
		handleeditreq(req);
		rendertext();
	<-themech =>
		reloadcolors();
		rendertext();
	}
}

# ---------- UI construction ----------

buildui()
{
	cmds := array[] of {
		". configure -background " + c_bg,
		"frame .main",
		"scrollbar .main.sb -command {.main.t yview}",
		"text .main.t -wrap none -yscrollcommand {.main.sb set}" +
			" -font " + EDFONT +
			" -background " + c_bg +
			" -foreground " + c_fg +
			" -selectbackground " + c_sel +
			" -selectforeground " + c_seltext,
		"pack .main.sb -side left -fill y",
		"pack .main.t -side left -fill both -expand 1",
		"pack .main -side top -fill both -expand 1",
		"label .status -anchor w -background " + c_bg + " -foreground " + c_dim,
		"entry .prompt -background " + c_bg + " -foreground " + c_fg,
		"pack .status -side bottom -fill x",
		"pack propagate . 0",
		# button 2 the menu, button 3 plumbs (Plan 9's look)
		"bind .main.t <ButtonPress-2> {send act menu %X %Y}",
		"bind .main.t <Motion-Button-2> {}",
		"bind .main.t <ButtonRelease-3> {send act look %x %y}",
		"bind .main.t <Motion-Button-3> {}",
		"bind .prompt <Key-\n> {send act promptdone}",
	};
	tkcmds(cmds);
	tk->cmd(top, sys->sprint("bind .prompt <Key-%c> {send act promptcancel}", 16r1b));
	tk->cmd(top, "focus .main.t");
	tk->cmd(top, "update");
}

tkcmds(cmds: array of string)
{
	for(i := 0; i < len cmds; i++){
		e := tk->cmd(top, cmds[i]);
		if(e != nil && len e > 0 && e[0] == '!')
			sys->fprint(stderr, "edit: tk error %s on %s\n", e, cmds[i]);
	}
}

# ---------- Action dispatch (menu items + prompt completion) ----------

handleaction(a: string)
{
	(nil, toks) := sys->tokenize(a, " ");
	if(toks == nil)
		return;
	tok := hd toks;
	case tok {
	"menu" =>
		buildmenu();
		tk->cmd(top, ".ctx post " + menuxyt(toks));
	"promptdone" =>
		val := tk->cmd(top, ".prompt get");
		endprompt();
		finishprompt(val);
		rendertext();
	"promptcancel" =>
		endprompt();
		promptkind = PNONE;
		rendertext();
	"look" =>
		if(tl toks != nil && tl tl toks != nil)
			look(hd tl toks, hd tl tl toks);
	"undo" =>	doundo(); rendertext();
	"redo" =>	doredo(); rendertext();
	"save" =>	dosave(); rendertext();
	"saveas" =>	startsaveas();
	"find" =>	startfind();
	"replace" =>	startreplace();
	"goto" =>	startgoto();
	"selall" =>	selectall(); rendertext();
	"cut" =>	docut(); rendertext();
	"copy" =>	docopy();
	"paste" =>	dopaste(); rendertext();
	"exit" =>
		if(mayclose()){
			postnote(1, sys->pctl(0, nil), "kill");
			exit;
		}
	}
}

# Button 3: the selection, if it is under the pointer, or the word
# under it, to the plumber, from the file's directory
look(x, y: string)
{
	if(plumbmsg == nil){
		setstatusmsg("no plumber");
		return;
	}
	at := tk->cmd(top, ".main.t index @" + x + "," + y);
	text := "";
	attr := "";
	if(tk->cmd(top, ".main.t tag ranges sel") != "" &&
	   tk->cmd(top, ".main.t compare sel.first <= " + at) == "1" &&
	   tk->cmd(top, ".main.t compare sel.last >= " + at) == "1")
		text = tk->cmd(top, ".main.t get sel.first sel.last");
	else{
		(nil, w) := sys->tokenize(at, ".");
		if(len w != 2)
			return;
		c := int hd tl w;
		line := tk->cmd(top, ".main.t get {" + at + " linestart} {" + at + " lineend}");
		if(c > len line)
			c = len line;
		for(i := c; i > 0 && line[i-1] != ' ' && line[i-1] != '\t'; i--)
			;
		for(j := c; j < len line && line[j] != ' ' && line[j] != '\t'; j++)
			;
		text = line[i:j];
		attr = "click=" + string (c - i);
	}
	if(text == "")
		return;
	dir := "";
	if(doc.filepath != ""){
		for(k := len doc.filepath - 1; k > 0 && doc.filepath[k] != '/'; k--)
			;
		dir = doc.filepath[0:k];
	}
	msg := ref Msg("WmEditor", "", dir, "text", attr, array of byte text);
	if(msg.send() < 0)
		setstatusmsg(sys->sprint("cannot plumb %s: %r", text));
}

buildmenu()
{
	tk->cmd(top, "destroy .ctx");
	tk->cmd(top, "menu .ctx");
	mitem("undo", "undo");
	mitem("redo", "redo");
	tk->cmd(top, ".ctx add separator");
	mitem("cut", "cut");
	mitem("copy", "copy");
	mitem("paste", "paste");
	mitem("select all", "selall");
	tk->cmd(top, ".ctx add separator");
	mitem("find", "find");
	mitem("replace", "replace");
	mitem("goto line", "goto");
	tk->cmd(top, ".ctx add separator");
	mitem("save", "save");
	mitem("save as", "saveas");
	mitem("exit", "exit");
}

mitem(label, verb: string)
{
	tk->cmd(top, sys->sprint(".ctx add command -label {%s} -command {send act %s}", label, verb));
}

menuxyt(toks: list of string): string
{
	if(toks != nil && tl toks != nil && tl tl toks != nil){
		x := hd tl toks;
		if(x != "" && x[0] >= '0' && x[0] <= '9')
			return x + " " + hd tl tl toks;
	}
	return "40 40";
}

# ---------- Rendering: the text widget is a view of the document ----------

# Rebuild the text widget from the document model, then reflect the
# cursor and selection.  The document model stays the single source of
# truth (so undo / find / the 9P body all keep working unchanged); the
# widget is a pure renderer that also gives us native mouse + scrolling.
rendertext()
{
	if(top == nil)
		return;
	tk->cmd(top, ".main.t delete 1.0 end");
	tk->cmd(top, ".main.t insert end " + tk->quote(getbodytext()));
	tk->cmd(top, ".main.t tag remove sel 1.0 end");
	if(doc.selactive)
		tk->cmd(top, sys->sprint(".main.t tag add sel %d.%d %d.%d",
			doc.selstartline+1, doc.selstartcol, doc.selendline+1, doc.selendcol));
	tk->cmd(top, sys->sprint(".main.t mark set insert %d.%d", doc.curline+1, doc.curcol));
	tk->cmd(top, ".main.t see insert");
	recalcvis();
	updatestatus();
	tk->cmd(top, "update");
}

# After native mouse handling, copy the widget's cursor and selection
# back into the document model.
syncfromwidget()
{
	(l, c) := parseindex(tk->cmd(top, ".main.t index insert"));
	if(l >= 0){
		doc.curline = l;
		doc.curcol = c;
	}
	sf := tk->cmd(top, ".main.t index sel.first");
	if(sf != nil && len sf > 0 && sf[0] >= '0' && sf[0] <= '9'){
		sl := tk->cmd(top, ".main.t index sel.last");
		(a, b) := parseindex(sf);
		(d, e) := parseindex(sl);
		if(a >= 0 && d >= 0){
			doc.selactive = 1;
			doc.selstartline = a; doc.selstartcol = b;
			doc.selendline = d; doc.selendcol = e;
		}
	} else
		doc.selactive = 0;
}

# "L.C" -> (L-1, C); (-1, 0) if unparseable.
parseindex(s: string): (int, int)
{
	if(s == nil || len s == 0 || s[0] < '0' || s[0] > '9')
		return (-1, 0);
	(ls, cs) := splitdot(s);
	(l, nil) := str->toint(ls, 10);
	(c, nil) := str->toint(cs, 10);
	return (l - 1, c);
}

splitdot(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == '.')
			return (s[:i], s[i+1:]);
	return (s, "0");
}

recalcvis()
{
	ah := int tk->cmd(top, ".main.t cget -actheight");
	rowpx := 16;
	if(ah > 0)
		vislines = ah / rowpx;
	if(vislines < 1)
		vislines = 1;
}

# A message for the status line (a find's), shown in place of the
# position until the next key or click.
note := "";

updatestatus()
{
	if(prompting || top == nil)
		return;
	if(note != ""){
		tk->cmd(top, ".status configure -text " + tk->quote(note));
		return;
	}
	name := doc.filepath;
	if(name == "")
		name = "(new)";
	dq := "";
	if(doc.dirty)
		dq = " *";
	s := sys->sprint("%s%s    -    Ln %d, Col %d", name, dq, doc.curline+1, doc.curcol+1);
	tk->cmd(top, ".status configure -text " + tk->quote(s));
}

# a message in the status line, shown now
setstatusmsg(m: string)
{
	if(prompting || top == nil)
		return;
	tk->cmd(top, ".status configure -text " + tk->quote(m) + "; update");
}

# ---------- Status-bar prompt (find / goto / replace / save-as) ----------

PNONE, PFIND, PGOTO, PREPLACEFIND, PREPLACEWITH, PSAVEAS: con iota;
promptkind := PNONE;
preplacefind := "";

beginprompt(kind: int, label: string)
{
	promptkind = kind;
	prompting = 1;
	tk->cmd(top, ".status configure -text " + tk->quote(label));
	tk->cmd(top, ".prompt delete 0 end");
	tk->cmd(top, "pack .prompt -side bottom -fill x");
	tk->cmd(top, "focus .prompt");
	tk->cmd(top, "update");
}

endprompt()
{
	prompting = 0;
	tk->cmd(top, "pack forget .prompt");
	tk->cmd(top, "focus .main.t");
	tk->cmd(top, "update");
}

finishprompt(val: string)
{
	case promptkind {
	PFIND =>
		if(val != ""){
			doc.searchstr = val;
			findnext();
		}
	PGOTO =>
		if(val != ""){
			(ln, nil) := str->toint(val, 10);
			if(ln > 0){
				doc.curline = ln - 1;
				if(doc.curline >= doc.nlines)
					doc.curline = doc.nlines - 1;
				doc.curcol = 0;
				scrolltocursor();
			}
		}
	PREPLACEFIND =>
		preplacefind = val;
		beginprompt(PREPLACEWITH, "Replace with:");
		return;		# chained — keep prompting
	PREPLACEWITH =>
		doreplace(preplacefind, val);
	PSAVEAS =>
		if(val != "")
			dosaveas(val);
	}
	promptkind = PNONE;
}

# ---------- Colour management ----------

col(v: int): string
{
	return sys->sprint("#%06xff", v & 16rFFFFFF);
}

loadcolors()
{
	lucitheme := load Lucitheme Lucitheme->PATH;
	if(lucitheme != nil){
		th := lucitheme->gettheme();
		c_bg = col(th.editbg >> 8);
		c_fg = col(th.edittext >> 8);
		c_sel = col(th.selbg >> 8);
		c_seltext = col(th.seltext >> 8);
		c_dim = col(th.editstattext >> 8);	# the status line: editlineno read 2:1 as text
		c_cursor = col(th.editcursor >> 8);
	} else {
		c_bg = col(BG >> 8);
		c_fg = col(FG >> 8);
		c_sel = col(SELCOL >> 8);
		c_seltext = col(BG >> 8);
		c_dim = col(LNCOL >> 8);
		c_cursor = col(CURSORCOL >> 8);
	}
}

# ---------- Handle 9P requests on the main thread ----------

handleeditreq(req: ref EditReq)
{
	case req.op {
	Rgetbody =>
		req.reply <-= getbodytext();
	Rsetbody =>
		setbodytext(req.data);
		postevent("modified");
		req.reply <-= "ok";
	Rgetaddr =>
		req.reply <-= sys->sprint("%d %d", doc.curline + 1, doc.curcol + 1);
	Rsetaddr =>
		(line, rest) := splitfirst(req.data);
		(col, nil) := splitfirst(rest);
		(ln, nil) := str->toint(line, 10);
		(cn, nil) := str->toint(col, 10);
		if(ln > 0) {
			doc.curline = ln - 1;
			if(doc.curline >= doc.nlines)
				doc.curline = doc.nlines - 1;
		}
		if(cn > 0) {
			doc.curcol = cn - 1;
			fixcol();
		}
		scrolltocursor();
		req.reply <-= "ok";
	Rdoctl =>
		req.reply <-= handledocctl(req.data);
	Rgetindex =>
		d := sys->sprint("%d %s %d\n", doc.id, doc.filepath, doc.dirty);
		req.reply <-= d;
	Rgctl =>
		req.reply <-= handlegctl(req.data);
	}
}

getbodytext(): string
{
	s := "";
	for(i := 0; i < doc.nlines; i++) {
		if(i > 0)
			s += "\n";
		s += doc.lines[i];
	}
	return s;
}

setbodytext(text: string)
{
	doc.nlines = 0;
	doc.lines = array[1024] of string;
	start := 0;
	for(i := 0; i < len text; i++) {
		if(text[i] == '\n') {
			growbuf();
			doc.lines[doc.nlines] = text[start:i];
			doc.nlines++;
			start = i + 1;
		}
	}
	growbuf();
	if(start < len text)
		doc.lines[doc.nlines] = text[start:];
	else
		doc.lines[doc.nlines] = "";
	doc.nlines++;
	doc.dirty = 1;
	doc.curline = 0;
	doc.curcol = 0;
	doc.topline = 0;
	doc.selactive = 0;
	doc.undocount = 0;
	doc.redocount = 0;
}

handledocctl(cmd: string): string
{
	(op, rest) := splitfirst(cmd);
	op = str->tolower(op);
	case op {
	"insert" or "replace" or "replaceall" =>
		;	# text, taken as it is
	* =>
		(op, rest) = splitfirst(chomp(cmd));
		op = str->tolower(op);
	}
	case op {
	"save" =>
		# In this name space, under the document's own name: for a
		# client that is in it too.  It answered ok whatever happened.
		if(doc.filepath == "")
			return "error: the document has no name";
		if(doc.foreign)
			return "error: the document's name is not this editor's to write";
		if(!savefile(doc.filepath))
			return sys->sprint("error: cannot save %s: %r", doc.filepath);
		return "ok";
	"goto" =>
		(lns, nil) := str->toint(rest, 10);
		if(lns > 0) {
			doc.curline = lns - 1;
			if(doc.curline >= doc.nlines)
				doc.curline = doc.nlines - 1;
			doc.curcol = 0;
			scrolltocursor();
		}
		return "ok";
	"find" =>
		if(rest != "") {
			doc.searchstr = rest;
			findnext();
		}
		return "ok";
	"saveas" =>
		if(rest == "")
			return "error: saveas needs a name";
		doc.filepath = rest;
		doc.foreign = 0;
		if(!savefile(doc.filepath))
			return sys->sprint("error: cannot save %s: %r", rest);
		tkclient->settitle(top, titlestr());
		return "ok";
	"name" =>
		if(rest != "") {
			doc.filepath = rest;
			doc.foreign = 0;
			tkclient->settitle(top, titlestr());
		}
		return "ok";
	"remote" =>
		# A name in the client's name space, not this one (the editor
		# tool's, whose view of the files is the agent's): the client
		# reads and writes the file itself, through body.  The editor
		# does neither under such a name: it used to be told to open and
		# save the agent's names itself, in its own name space, where a
		# name is another file (another activity's scratch, the file
		# under an overlay) and nothing is read-only.
		if(rest != "") {
			doc.filepath = rest;
			doc.foreign = 1;
			tkclient->settitle(top, titlestr());
		}
		return "ok";
	"saved" =>
		# The client wrote the text under the remote name.
		if(doc.foreign && rest == doc.filepath) {
			doc.dirty = 0;
			tkclient->settitle(top, titlestr());
			postevent("save " + doc.filepath);
		}
		return "ok";
	"clean" =>
		doc.dirty = 0;
		return "ok";
	"dirty" =>
		doc.dirty = 1;
		return "ok";
	"insert" =>
		# insert <line> <col> <text>
		(ls, r2) := splitfirst(rest);
		(cs, nil) := splitfirst(r2);
		text := "";
		if(len r2 > len cs)
			text = r2[len cs + 1:];
		(ln, nil) := str->toint(ls, 10);
		(cn, nil) := str->toint(cs, 10);
		if(ln > 0 && cn > 0) {
			doc.curline = ln - 1;
			doc.curcol = cn - 1;
			if(doc.curline >= doc.nlines)
				doc.curline = doc.nlines - 1;
			fixcol();
			doc.selactive = 0;
			pushreplace(UndoReplace, doc.curline, doc.curcol, "", text);
			insertstring(text);
			doc.dirty = 1;
			postevent("modified");
		}
		return "ok";
	"delete" =>
		# delete <startline> <startcol> <endline> <endcol>
		(sls, r2) := splitfirst(rest);
		(scs, r3) := splitfirst(r2);
		(els, r4) := splitfirst(r3);
		(ecs, nil) := splitfirst(r4);
		(sl, nil) := str->toint(sls, 10);
		(sc, nil) := str->toint(scs, 10);
		(el, nil) := str->toint(els, 10);
		(ec, nil) := str->toint(ecs, 10);
		if(sl > 0 && sc > 0 && el > 0 && ec > 0) {
			doc.selactive = 1;
			(doc.selstartline, doc.selstartcol) = within(sl - 1, sc - 1);
			(doc.selendline, doc.selendcol) = within(el - 1, ec - 1);
			deletesel();
			postevent("modified");
		}
		return "ok";
	"replace" =>
		# replace <find> \t <repl>
		# The find and replacement strings are separated by a tab character
		(f, rp) := splittab(argtext(cmd));
		if(f != "") {
			doreplace(f, rp);
			postevent("modified");
		}
		return "ok";
	"replaceall" =>
		# replaceall <find> \t <repl>
		(f, rp) := splittab(argtext(cmd));
		if(f != "") {
			n := doreplaceall(f, rp);
			postevent("modified");
			return sys->sprint("ok %d", n);
		}
		return "ok 0";
	* =>
		return "error: unknown ctl command: " + op;
	}
}

# A client is refused however often it asks: there may be nobody to see
# that it was.  It discards the changes by saying so (1/ctl's clean).
Eunsaved: con "error: the document has unsaved changes";

handlegctl(cmd: string): string
{
	(op, rest) := splitfirst(chomp(cmd));
	op = str->tolower(op);
	case op {
	"open" =>
		sys->fprint(stderr, "edit: handlegctl open: rest=%s\n", rest);
		if(rest != "") {
			if(doc.dirty){
				note = "Not opened: " + rest + " (changes here are not saved)";
				return Eunsaved;
			}
			if((err := loadfile(rest)) != nil)
				return "error: " + err;
			doc.filepath = rest;
			doc.foreign = 0;
			sys->fprint(stderr, "edit: handlegctl open: loaded %d lines\n", doc.nlines);
			tkclient->settitle(top, titlestr());
			postevent("opened " + doc.filepath);
		}
		return "ok";
	"new" =>
		if(doc.dirty)
			return Eunsaved;
		doc.lines = array[1024] of string;
		doc.lines[0] = "";
		doc.nlines = 1;
		doc.curline = 0;
		doc.curcol = 0;
		doc.topline = 0;
		doc.dirty = 0;
		doc.filepath = "";
		doc.foreign = 0;
		doc.selactive = 0;
		doc.undocount = 0;
		doc.redocount = 0;
		tkclient->settitle(top, titlestr());
		postevent("new");
		return "ok";
	"quit" =>
		# A client's quit saves nothing.  It saved a changed document
		# under its name first, as the user's own quit does: a client
		# that had set the name and the text (the editor tool's open,
		# then write) so wrote any file it could name, read-only to it
		# or not, by asking to close.  And it answered ok when it had
		# not quit.
		if(doc.dirty)
			return Eunsaved;
		postevent("quit");
		postnote(1, sys->pctl(0, nil), "kill");
		exit;
	* =>
		return "error: unknown global ctl: " + op;
	}
}

postevent(msg: string)
{
	if(evops != nil)
		evops <-= ref Evop.Post(msg);
}

# ---------- 9P File Server ----------

# --- Real-file IPC for Veltro tool access ---
# Named "editor" (not "edit") to match the tool name and avoid confusion with the "edit" tool.

MNTPT: con "/mnt/edit";
BINDPT: con "/edit";
user: string;

startfsys()
{
	styx = load Styx Styx->PATH;
	if(styx == nil) {
		sys->fprint(stderr, "edit: can't load Styx: %r\n");
		return;
	}
	styx->init();

	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil) {
		sys->fprint(stderr, "edit: can't load Styxservers: %r\n");
		return;
	}
	styxservers->init(styx);

	user = readf("/dev/user");
	if(user == nil)
		user = "inferno";

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		sys->fprint(stderr, "edit: pipe: %r\n");
		return;
	}

	evops = chan of ref Evop;
	spawn evhub();
	serveconn(fds[0]);
	fds[0] = nil;

	# Ensure mount and bind targets exist
	mkdirq("/mnt");
	mkdirq(MNTPT);
	mkdirq(BINDPT);
	# Mount and bind
	if(sys->mount(fds[1], nil, MNTPT, Sys->MREPL|Sys->MCREATE, nil) < 0)
		sys->fprint(stderr, "edit: mount %s: %r\n", MNTPT);
	else if(sys->bind(MNTPT, BINDPT, Sys->MREPL|Sys->MCREATE) < 0)
		sys->fprint(stderr, "edit: bind %s %s: %r\n", MNTPT, BINDPT);
	else
		sys->fprint(stderr, "edit: 9P ready at %s\n", BINDPT);

	# Posted in #seditor (post9p(2)), for whoever is not in this name
	# space: the editor tool (tools9p mounts it at /mnt/editor),
	# Lucifer's context zone.  A second editor is #seditor/fs.1.
	post9p = load Post9p Post9p->PATH;
	if(post9p == nil) {
		sys->fprint(stderr, "edit: cannot load %s: %r\n", Post9p->PATH);
		return;
	}
	post9p->init();
	conns := chan of ref Sys->FD;
	(p, perr) := post9p->post("editor", conns);
	if(p == nil) {
		sys->fprint(stderr, "edit: post: %s\n", perr);
		return;
	}
	posting = p;
	spawn connserver(conns);
	sys->fprint(stderr, "edit: posted %s\n", p.path);
}

posting: ref Post;

connserver(conns: chan of ref Sys->FD)
{
	for(;;)
		serveconn(<-conns);
}

# One 9P connection, its own Styxserver; the document is the editor's,
# through editreq, and events through evhub.
serveconn(fd: ref Sys->FD)
{
	navops := chan of ref Navop;
	spawn navigator(navops);
	(tchan, srv) := Styxserver.new(fd, Navigator.new(navops), big 0);
	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc, navops);
	<-pidc;
}

#
# event: one line an event, a read waiting for the next.  Each open has
# its own queue (no reader takes another's), so the hub, one proc for
# every connection, keeps them; a read is a stream, whatever its offset.
#
Evop: adt {
	pick {
	Open =>
		srv:	ref Styxserver;
		fid:	int;
	Read =>
		srv:	ref Styxserver;
		m:	ref Tmsg.Read;
	Flush =>
		srv:	ref Styxserver;
		tag:	int;
		done:	chan of int;
	Clunk =>
		srv:	ref Styxserver;
		fid:	int;
	Post =>
		msg:	string;
	}
};
evops: chan of ref Evop;

Evq: adt {
	srv:	ref Styxserver;
	fid:	int;
	q:	list of string;
	rd:	ref Tmsg.Read;
};

evhub()
{
	qs: list of ref Evq;
	for(;;) {
		op := <-evops;
		pick o := op {
		Open =>
			qs = ref Evq(o.srv, o.fid, nil, nil) :: qs;
		Read =>
			for(l := qs; l != nil; l = tl l)
				if((hd l).srv == o.srv && (hd l).fid == o.m.fid) {
					(hd l).rd = o.m;
					evreply(hd l);
				}
		Flush =>
			for(l := qs; l != nil; l = tl l)
				if((hd l).srv == o.srv && (hd l).rd != nil && (hd l).rd.tag == o.tag)
					(hd l).rd = nil;
			o.done <-= 1;
		Clunk =>
			nl: list of ref Evq;
			for(l := qs; l != nil; l = tl l)
				if((hd l).srv != o.srv || (hd l).fid != o.fid)
					nl = hd l :: nl;
			qs = nl;
		Post =>
			for(l := qs; l != nil; l = tl l) {
				(hd l).q = appendstr((hd l).q, o.msg);
				evreply(hd l);
			}
		}
	}
}

evreply(e: ref Evq)
{
	if(e.rd == nil || e.q == nil)
		return;
	b := array of byte (hd e.q + "\n");
	e.q = tl e.q;
	if(len b > e.rd.count)
		b = b[0:e.rd.count];
	e.srv.reply(ref Rmsg.Read(e.rd.tag, b));
	e.rd = nil;
}

appendstr(l: list of string, s: string): list of string
{
	if(l == nil)
		return s :: nil;
	return hd l :: appendstr(tl l, s);
}

# Static directory tables for the navigator

PERM_DIR: con 8r755 | Sys->DMDIR;
PERM_RW: con 8r666;
PERM_RO: con 8r444;

# File info for stat/walk
FileInfo: adt {
	name:	string;
	qpath:	big;
	qtype:	int;
	perm:	int;
};

# Root directory entries
# qpath values: mkqpath(docid, ftype) = big ((docid << QSHIFT) | ftype)
# mkqpath(0, Ggctl)=big 1, mkqpath(0, Gindex)=big 2, mkqpath(1, Fdir)=big 256
rootfiles := array[] of {
	FileInfo("ctl",   big 1,   Sys->QTFILE, PERM_RW),
	FileInfo("index", big 2,   Sys->QTFILE, PERM_RO),
	FileInfo("1",     big 256, Sys->QTDIR,  PERM_DIR),
};

# Per-document directory entries
docfiles := array[] of {
	FileInfo("body",  big 0, Sys->QTFILE, PERM_RW),    # qpath filled in per-doc
	FileInfo("ctl",   big 0, Sys->QTFILE, PERM_RW),
	FileInfo("event", big 0, Sys->QTFILE, PERM_RO),
	FileInfo("addr",  big 0, Sys->QTFILE, PERM_RW),
};

mkfilestat(fi: FileInfo, qpath: big): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = fi.name;
	d.uid = user;
	d.gid = user;
	d.qid.path = qpath;
	d.qid.vers = 0;
	d.qid.qtype = fi.qtype;
	d.mode = fi.perm;
	return d;
}

mkdirstat(name: string, qpath: big): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.qid.path = qpath;
	d.qid.vers = 0;
	d.qid.qtype = Sys->QTDIR;
	d.mode = PERM_DIR;
	return d;
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dostat(n.path);

		Walk =>
			did := qiddoc(n.path);
			fid := qidfile(n.path);

			if(n.name == "..") {
				if(did > 0)
					n.reply <-= (mkdirstat(".", big Groot), nil);
				else
					n.reply <-= (mkdirstat(".", big Groot), nil);
				continue;
			}

			# Walking from root dir
			if(did == 0 && fid == Groot) {
				found := 0;
				for(i := 0; i < len rootfiles; i++) {
					if(rootfiles[i].name == n.name) {
						n.reply <-= (mkfilestat(rootfiles[i], rootfiles[i].qpath), nil);
						found = 1;
						break;
					}
				}
				if(!found)
					n.reply <-= (nil, Styxservers->Enotfound);
				continue;
			}

			# Walking from a doc dir
			if(did > 0 && fid == Fdir) {
				found := 0;
				for(i := 0; i < len docfiles; i++) {
					if(docfiles[i].name == n.name) {
						# Compute actual qpath for this doc
						ft: int;
						case n.name {
						"body"  => ft = Fbody;
						"ctl"   => ft = Fctl;
						"event" => ft = Fevent;
						"addr"  => ft = Faddr;
						* => ft = 0;
						}
						qp := mkqpath(did, ft);
						fi := FileInfo(n.name, qp, docfiles[i].qtype, docfiles[i].perm);
						n.reply <-= (mkfilestat(fi, qp), nil);
						found = 1;
						break;
					}
				}
				if(!found)
					n.reply <-= (nil, Styxservers->Enotfound);
				continue;
			}

			n.reply <-= (nil, Styxservers->Enotfound);

		Readdir =>
			did := qiddoc(m.path);
			fid := qidfile(m.path);

			if(did == 0 && fid == Groot) {
				# Root directory
				i := n.offset;
				count := n.count;
				for(j := i; j < len rootfiles && count > 0; j++) {
					n.reply <-= (mkfilestat(rootfiles[j], rootfiles[j].qpath), nil);
					count--;
				}
				n.reply <-= (nil, nil);
				continue;
			}

			if(did > 0 && fid == Fdir) {
				# Doc directory
				i := n.offset;
				count := n.count;
				for(j := i; j < len docfiles && count > 0; j++) {
					ft: int;
					case docfiles[j].name {
					"body"  => ft = Fbody;
					"ctl"   => ft = Fctl;
					"event" => ft = Fevent;
					"addr"  => ft = Faddr;
					* => ft = 0;
					}
					qp := mkqpath(did, ft);
					fi := FileInfo(docfiles[j].name, qp, docfiles[j].qtype, docfiles[j].perm);
					n.reply <-= (mkfilestat(fi, qp), nil);
					count--;
				}
				n.reply <-= (nil, nil);
				continue;
			}

			n.reply <-= (nil, "not a directory");
		}
	}
}

dostat(path: big): (ref Sys->Dir, string)
{
	did := qiddoc(path);
	fid := qidfile(path);

	# Root
	if(did == 0 && fid == Groot)
		return (mkdirstat(".", big Groot), nil);

	# Global files
	if(did == 0) {
		for(i := 0; i < len rootfiles; i++)
			if(rootfiles[i].qpath == path)
				return (mkfilestat(rootfiles[i], path), nil);
		return (nil, Styxservers->Enotfound);
	}

	# Doc directory
	if(fid == Fdir)
		return (mkdirstat(string did, mkqpath(did, Fdir)), nil);

	# Doc files
	for(i := 0; i < len docfiles; i++) {
		ft: int;
		case docfiles[i].name {
		"body"  => ft = Fbody;
		"ctl"   => ft = Fctl;
		"event" => ft = Fevent;
		"addr"  => ft = Faddr;
		* => ft = 0;
		}
		if(fid == ft) {
			qp := mkqpath(did, ft);
			fi := FileInfo(docfiles[i].name, qp, docfiles[i].qtype, docfiles[i].perm);
			return (mkfilestat(fi, qp), nil);
		}
	}

	return (nil, Styxservers->Enotfound);
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver,
	pidc: chan of int, navops: chan of ref Navop)
{
	pidc <-= sys->pctl(Sys->FORKNS|Sys->NEWFD, 1 :: 2 :: srv.fd.fd :: nil);
	refused: list of int;	# fids whose ctl request was refused part way

Serve:
	while((gm := <-tchan) != nil) {
		pick m := gm {
		Readerror =>
			break Serve;

		Open =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.open(m);
				break;
			}
			mode := styxservers->openmode(m.mode);
			if(mode < 0) {
				srv.reply(ref Rmsg.Error(m.tag, Styxservers->Ebadarg));
				break;
			}
			qid := Sys->Qid(c.path, 0, c.qtype);
			c.open(mode, qid);
			c.data = nil;
			if(qiddoc(c.path) > 0 && qidfile(c.path) == Fevent)
				evops <-= ref Evop.Open(srv, m.fid);
			srv.reply(ref Rmsg.Open(m.tag, qid, srv.iounit()));

		Read =>
			(c, rerr) := srv.canread(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, rerr));
				break;
			}
			if(c.qtype & Sys->QTDIR) {
				srv.read(m);
				break;
			}
			if(qiddoc(c.path) > 0 && qidfile(c.path) == Fbody) {
				# the text as it was at this open's first read, so a
				# reader taking it in pieces gets one text
				if(c.data == nil || m.offset == big 0) {
					reply := chan of string;
					editreq <-= ref EditReq(Rgetbody, qiddoc(c.path), "", reply);
					c.data = array of byte <-reply;
				}
				srv.reply(styxservers->readbytes(m, c.data));
				break;
			}
			handlefsread(srv, m, c);

		Write =>
			(c, werr) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, werr));
				break;
			}
			if(qiddoc(c.path) > 0 && qidfile(c.path) == Fbody) {
				# the body is what this open has written, from offset
				# 0: a text longer than one message arrives in pieces
				if(m.offset == big 0 || c.data == nil)
					c.data = m.data;
				else {
					b := array[len c.data + len m.data] of byte;
					b[0:] = c.data;
					b[len c.data:] = m.data;
					c.data = b;
				}
				reply := chan of string;
				editreq <-= ref EditReq(Rsetbody, qiddoc(c.path), string c.data, reply);
				<-reply;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
				break;
			}
			if(isctlfile(c.path)) {
				# One request is one write, sent as several messages
				# when it is longer than one, each but the last full:
				# gathered here and run at the first that is not full,
				# or at the clunk.  Each message was a command of its
				# own, so the end of a long "insert" or "find", which
				# is the client's text, was run as one ("saveas ...").
				if(inlist(m.fid, refused) || len c.data + len m.data > MAXCTL) {
					c.data = nil;
					if(!inlist(m.fid, refused))
						refused = m.fid :: refused;
					srv.reply(ref Rmsg.Error(m.tag, "error: ctl request too long"));
					break;
				}
				whole := m.data;
				if(len c.data > 0) {
					whole = array[len c.data + len m.data] of byte;
					whole[0:] = c.data;
					whole[len c.data:] = m.data;
				}
				if(len m.data >= srv.iounit()) {
					c.data = whole;
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
					break;
				}
				c.data = nil;
				result := runctl(c.path, string whole);
				if(len result >= 6 && result[0:6] == "error:")
					srv.reply(ref Rmsg.Error(m.tag, result));
				else
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				break;
			}
			handlefswrite(srv, m, c);

		Flush =>
			done := chan of int;
			evops <-= ref Evop.Flush(srv, m.oldtag, done);
			<-done;
			srv.default(gm);

		Clunk =>
			cf := srv.getfid(m.fid);
			if(cf != nil && isctlfile(cf.path) && len cf.data > 0) {
				held := string cf.data;
				cf.data = nil;
				runctl(cf.path, held);
			}
			if(inlist(m.fid, refused)) {
				kept: list of int;
				for(rl := refused; rl != nil; rl = tl rl)
					if(hd rl != m.fid)
						kept = hd rl :: kept;
				refused = kept;
			}
			evops <-= ref Evop.Clunk(srv, m.fid);
			srv.clunk(m);

		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
}

handlefsread(srv: ref Styxserver, m: ref Tmsg.Read, c: ref Fid)
{
	did := qiddoc(c.path);
	fid := qidfile(c.path);

	# Global files
	if(did == 0) {
		case fid {
		Ggctl =>
			srv.reply(styxservers->readstr(m, "edit\n"));
			return;
		Gindex =>
			reply := chan of string;
			editreq <-= ref EditReq(Rgetindex, 0, "", reply);
			data := <-reply;
			srv.reply(styxservers->readstr(m, data));
			return;
		}
		srv.reply(ref Rmsg.Error(m.tag, Styxservers->Eperm));
		return;
	}

	# Per-doc files (body is serveloop's)
	case fid {
	Fctl =>
		srv.reply(styxservers->readstr(m, ""));
	Fevent =>
		evops <-= ref Evop.Read(srv, m);
	Faddr =>
		reply := chan of string;
		editreq <-= ref EditReq(Rgetaddr, did, "", reply);
		data := <-reply;
		srv.reply(styxservers->readstr(m, data + "\n"));
	* =>
		srv.reply(ref Rmsg.Error(m.tag, Styxservers->Eperm));
	}
}

# The longest request a ctl file takes.
MAXCTL: con 64*1024;

isctlfile(path: big): int
{
	did := qiddoc(path);
	fid := qidfile(path);
	return (did == 0 && fid == Ggctl) || (did > 0 && fid == Fctl);
}

# One whole request to a ctl file, the editor's answer.
runctl(path: big, data: string): string
{
	reply := chan of string;
	did := qiddoc(path);
	if(did == 0)
		editreq <-= ref EditReq(Rgctl, 0, data, reply);
	else
		editreq <-= ref EditReq(Rdoctl, did, data, reply);
	return <-reply;
}

inlist(v: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == v)
			return 1;
	return 0;
}

handlefswrite(srv: ref Styxserver, m: ref Tmsg.Write, c: ref Fid)
{
	did := qiddoc(c.path);
	fid := qidfile(c.path);
	data := string m.data;

	if(did == 0) {
		srv.reply(ref Rmsg.Error(m.tag, Styxservers->Eperm));
		return;
	}

	# Per-doc files (ctl is serveloop's)
	case fid {
	Faddr =>
		reply := chan of string;
		editreq <-= ref EditReq(Rsetaddr, did, data, reply);
		<-reply;
		srv.reply(ref Rmsg.Write(m.tag, len m.data));
	* =>
		srv.reply(ref Rmsg.Error(m.tag, Styxservers->Eperm));
	}
}

# ---------- Title ----------

titlestr(): string
{
	s := "Edit";
	if(doc.filepath != "")
		s += " " + doc.filepath;
	else
		s += " (new)";
	if(doc.dirty)
		s += " *";
	return s;
}

# ---------- Keyboard handling ----------

handlekey(key: int)
{
	note = "";
	ctrl := 0;
	if(key >= 1 && key <= 26 && key != Kbs && key != '\n' && key != '\t')
		ctrl = 1;

	if(ctrl) {
		case key {
		1 =>	# Ctrl-A: select all
			selectall();
		3 =>	# Ctrl-C: copy
			docopy();
		6 =>	# Ctrl-F: find
			startfind();
		7 =>	# Ctrl-G: find next
			findnext();
		8 =>	# Ctrl-H: replace
			startreplace();
		17 =>	# Ctrl-Q: quit
			if(mayclose()) {
				postevent("quit");
				postnote(1, sys->pctl(0, nil), "kill");
				exit;
			}
		19 =>	# Ctrl-S: save
			dosave();
		22 =>	# Ctrl-V: paste
			dopaste();
		24 =>	# Ctrl-X: cut
			docut();
		25 =>	# Ctrl-Y: redo
			doredo();
		26 =>	# Ctrl-Z: undo
			doundo();
		}
		return;
	}

	case key {
	Kbs =>
		if(deletesel())
			;
		else if(doc.curcol > 0) {
			pushundo(UndoDelete, doc.curline, doc.curcol-1, doc.lines[doc.curline][doc.curcol-1:doc.curcol]);
			doc.lines[doc.curline] = doc.lines[doc.curline][0:doc.curcol-1] + doc.lines[doc.curline][doc.curcol:];
			doc.curcol--;
			doc.dirty = 1;
		} else if(doc.curline > 0) {
			pushundo(UndoJoinLine, doc.curline-1, len doc.lines[doc.curline-1], doc.lines[doc.curline]);
			doc.curcol = len doc.lines[doc.curline-1];
			doc.lines[doc.curline-1] += doc.lines[doc.curline];
			deleteline(doc.curline);
			doc.curline--;
			doc.dirty = 1;
		}
	Kdel or DEL =>
		if(deletesel())
			;
		else if(doc.curcol < len doc.lines[doc.curline]) {
			pushundo(UndoDelete, doc.curline, doc.curcol, doc.lines[doc.curline][doc.curcol:doc.curcol+1]);
			doc.lines[doc.curline] = doc.lines[doc.curline][0:doc.curcol] + doc.lines[doc.curline][doc.curcol+1:];
			doc.dirty = 1;
		} else if(doc.curline < doc.nlines - 1) {
			pushundo(UndoJoinLine, doc.curline, len doc.lines[doc.curline], doc.lines[doc.curline+1]);
			doc.lines[doc.curline] += doc.lines[doc.curline+1];
			deleteline(doc.curline+1);
			doc.dirty = 1;
		}
	'\n' =>
		deletesel();
		rest := "";
		if(doc.curcol < len doc.lines[doc.curline])
			rest = doc.lines[doc.curline][doc.curcol:];
		pushundo(UndoSplitLine, doc.curline, doc.curcol, "");
		doc.lines[doc.curline] = doc.lines[doc.curline][0:doc.curcol];
		insertline(doc.curline+1, rest);
		doc.curline++;
		doc.curcol = 0;
		doc.dirty = 1;
	'\t' =>
		deletesel();
		insertchar('\t');
		doc.dirty = 1;
	Kup =>
		if(doc.curline > 0) {
			doc.curline--;
			fixcol();
		}
		doc.selactive = 0;
	Kdown =>
		if(doc.curline < doc.nlines - 1) {
			doc.curline++;
			fixcol();
		}
		doc.selactive = 0;
	Kleft =>
		if(doc.curcol > 0)
			doc.curcol--;
		else if(doc.curline > 0) {
			doc.curline--;
			doc.curcol = len doc.lines[doc.curline];
		}
		doc.selactive = 0;
	Kright =>
		if(doc.curcol < len doc.lines[doc.curline])
			doc.curcol++;
		else if(doc.curline < doc.nlines - 1) {
			doc.curline++;
			doc.curcol = 0;
		}
		doc.selactive = 0;
	Khome =>
		doc.curcol = 0;
		doc.selactive = 0;
	Kend =>
		doc.curcol = len doc.lines[doc.curline];
		doc.selactive = 0;
	Kpgup =>
		if(vislines > 0) {
			doc.curline -= vislines;
			if(doc.curline < 0)
				doc.curline = 0;
			fixcol();
		}
		doc.selactive = 0;
	Kpgdown =>
		if(vislines > 0) {
			doc.curline += vislines;
			if(doc.curline >= doc.nlines)
				doc.curline = doc.nlines - 1;
			fixcol();
		}
		doc.selactive = 0;
	Kesc =>
		doc.selactive = 0;
	* =>
		# a character: not a key keyboard.h gives (an arrow, a function
		# key), which would be typed as a private-use glyph
		if((key >= 16r20 && !(key >= Keyboard->Spec && key <= Keyboard->Specend)) || key == '\t') {
			deletesel();
			insertchar(key);
			doc.dirty = 1;
		}
	}

	scrolltocursor();
}

startgoto()
{
	beginprompt(PGOTO, "Go to line:");
}

startsaveas()
{
	if(doc.foreign)
		beginprompt(PSAVEAS, "Save as (" + doc.filepath + " is the agent's name for it):");
	else
		beginprompt(PSAVEAS, "Save as:");
}

dosaveas(path: string)
{
	doc.filepath = path;
	doc.foreign = 0;
	if(usersave(doc.filepath))
		tkclient->settitle(top, titlestr());
}

# ---------- Buffer manipulation ----------

insertchar(c: int)
{
	s := "";
	s[0] = c;
	pushundo(UndoInsert, doc.curline, doc.curcol, s);
	if(doc.curcol >= len doc.lines[doc.curline])
		doc.lines[doc.curline] += s;
	else
		doc.lines[doc.curline] = doc.lines[doc.curline][0:doc.curcol] + s + doc.lines[doc.curline][doc.curcol:];
	doc.curcol++;
}

insertstring(s: string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == '\n') {
			rest := "";
			if(doc.curcol < len doc.lines[doc.curline])
				rest = doc.lines[doc.curline][doc.curcol:];
			doc.lines[doc.curline] = doc.lines[doc.curline][0:doc.curcol];
			insertline(doc.curline+1, rest);
			doc.curline++;
			doc.curcol = 0;
		} else {
			if(doc.curcol >= len doc.lines[doc.curline])
				doc.lines[doc.curline] += s[i:i+1];
			else
				doc.lines[doc.curline] = doc.lines[doc.curline][0:doc.curcol] + s[i:i+1] + doc.lines[doc.curline][doc.curcol:];
			doc.curcol++;
		}
	}
}

insertline(at: int, s: string)
{
	growbuf();
	for(i := doc.nlines; i > at; i--)
		doc.lines[i] = doc.lines[i-1];
	doc.lines[at] = s;
	doc.nlines++;
}

deleteline(at: int)
{
	for(i := at; i < doc.nlines - 1; i++)
		doc.lines[i] = doc.lines[i+1];
	doc.lines[doc.nlines-1] = "";
	doc.nlines--;
	if(doc.nlines == 0) {
		doc.lines[0] = "";
		doc.nlines = 1;
	}
}

growbuf()
{
	if(doc.nlines >= len doc.lines) {
		newlines := array[len doc.lines * 2] of string;
		newlines[0:] = doc.lines;
		doc.lines = newlines;
	}
}

fixcol()
{
	if(doc.curcol > len doc.lines[doc.curline])
		doc.curcol = len doc.lines[doc.curline];
}

# A position a client gave, brought within the text.
within(line, col: int): (int, int)
{
	if(line >= doc.nlines)
		return (doc.nlines - 1, len doc.lines[doc.nlines - 1]);
	if(col > len doc.lines[line])
		col = len doc.lines[line];
	return (line, col);
}

scrolltocursor()
{
	if(vislines <= 0)
		return;
	if(doc.curline < doc.topline)
		doc.topline = doc.curline;
	else if(doc.curline >= doc.topline + vislines)
		doc.topline = doc.curline - vislines + 1;
}

# ---------- Selection ----------

selectall()
{
	doc.selactive = 1;
	doc.selstartline = 0;
	doc.selstartcol = 0;
	doc.selendline = doc.nlines - 1;
	doc.selendcol = len doc.lines[doc.nlines - 1];
	doc.curline = doc.selendline;
	doc.curcol = doc.selendcol;
}

getsel(): (int, int, int, int)
{
	if(!doc.selactive)
		return (0, 0, 0, 0);
	sl := doc.selstartline;
	sc := doc.selstartcol;
	el := doc.selendline;
	ec := doc.selendcol;
	if(sl > el || (sl == el && sc > ec)) {
		(sl, el) = (el, sl);
		(sc, ec) = (ec, sc);
	}
	return (sl, sc, el, ec);
}

getseltext(): string
{
	(sl, sc, el, ec) := getsel();
	if(!doc.selactive)
		return "";
	if(sl == el)
		return doc.lines[sl][sc:ec];
	s := doc.lines[sl][sc:];
	for(i := sl + 1; i < el; i++)
		s += "\n" + doc.lines[i];
	s += "\n" + doc.lines[el][0:ec];
	return s;
}

deletesel(): int
{
	if(!doc.selactive)
		return 0;
	(sl, sc, el, ec) := getsel();
	# Save selected text for undo
	seltext := getseltext();
	pushundo(UndoReplace, sl, sc, seltext);
	deleterange(sl, sc, el, ec);
	doc.selactive = 0;
	doc.dirty = 1;
	return 1;
}

# Take out text, which is at line and col, and leave the cursor there.
deletetext(line, col: int, text: string)
{
	eline := line;
	ecol := col;
	for(i := 0; i < len text; i++)
		if(text[i] == '\n') {
			eline++;
			ecol = 0;
		} else
			ecol++;
	deleterange(line, col, eline, ecol);
}

deleterange(sl, sc, el, ec: int)
{
	doc.lines[sl] = doc.lines[sl][0:sc] + doc.lines[el][ec:];
	for(i := sl + 1; i <= el; i++)
		deleteline(sl + 1);
	doc.curline = sl;
	doc.curcol = sc;
}

docopy()
{
	s := getseltext();
	if(s != "") {
		doc.snarf = s;
		snarfput(s);
	}
}

docut()
{
	docopy();
	deletesel();
}

dopaste()
{
	buf := snarfget();
	if(buf != "")
		doc.snarf = buf;
	if(doc.snarf != "") {
		deletesel();
		pushreplace(UndoReplace, doc.curline, doc.curcol, "", doc.snarf);
		insertstring(doc.snarf);
		doc.dirty = 1;
	}
}

# System clipboard via /chan/snarf, with an in-process fallback.
snarfput(s: string)
{
	fd := sys->create("/chan/snarf", Sys->OWRITE, 8r666);
	if(fd == nil)
		fd = sys->open("/chan/snarf", Sys->OWRITE);
	if(fd != nil){
		b := array of byte s;
		sys->write(fd, b, len b);
	}
}

snarfget(): string
{
	fd := sys->open("/chan/snarf", Sys->OREAD);
	if(fd == nil)
		return doc.snarf;
	s := "";
	buf := array[4096] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[cut:], len buf - cut);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, cut + n);
		s += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	if(s == "")
		return doc.snarf;
	return s;
}

# ---------- Undo ----------

pushundo(kind, line, col: int, text: string)
{
	pushreplace(kind, line, col, text, "");
}

pushreplace(kind, line, col: int, text, new: string)
{
	if(doc.undocount >= MAXUNDO) {
		for(i := 0; i < MAXUNDO - 1; i++)
			doc.undostack[i] = doc.undostack[i+1];
		doc.undocount = MAXUNDO - 1;
	}
	doc.undostack[doc.undocount] = ref Undo(kind, line, col, text, new);
	doc.undocount++;
	doc.redocount = 0;	# new edit clears redo stack
}

pushredo(kind, line, col: int, text, new: string)
{
	if(doc.redocount >= MAXUNDO) {
		for(i := 0; i < MAXUNDO - 1; i++)
			doc.redostack[i] = doc.redostack[i+1];
		doc.redocount = MAXUNDO - 1;
	}
	doc.redostack[doc.redocount] = ref Undo(kind, line, col, text, new);
	doc.redocount++;
}

doundo()
{
	if(doc.undocount <= 0)
		return;
	doc.undocount--;
	u := doc.undostack[doc.undocount];
	# Push inverse onto redo stack
	pushredo(u.kind, u.line, u.col, u.text, u.new);
	doc.selactive = 0;
	case u.kind {
	UndoInsert =>
		doc.lines[u.line] = doc.lines[u.line][0:u.col] + doc.lines[u.line][u.col + len u.text:];
		doc.curline = u.line;
		doc.curcol = u.col;
	UndoDelete =>
		doc.lines[u.line] = doc.lines[u.line][0:u.col] + u.text + doc.lines[u.line][u.col:];
		doc.curline = u.line;
		doc.curcol = u.col + len u.text;
	UndoReplace =>
		# what was there again, in place of what was put there
		deletetext(u.line, u.col, u.new);
		insertstring(u.text);
	UndoJoinLine =>
		rest := doc.lines[u.line][u.col:];
		doc.lines[u.line] = doc.lines[u.line][0:u.col];
		insertline(u.line + 1, rest);
		doc.curline = u.line + 1;
		doc.curcol = 0;
	UndoSplitLine =>
		if(u.line + 1 < doc.nlines) {
			doc.lines[u.line] += doc.lines[u.line + 1];
			deleteline(u.line + 1);
		}
		doc.curline = u.line;
		doc.curcol = u.col;
	}
	doc.dirty = 1;
}

doredo()
{
	if(doc.redocount <= 0)
		return;
	doc.redocount--;
	u := doc.redostack[doc.redocount];
	doc.selactive = 0;
	# Re-apply the original operation (inverse of undo)
	case u.kind {
	UndoInsert =>
		# Undo removed the insert; redo re-inserts
		doc.lines[u.line] = doc.lines[u.line][0:u.col] + u.text + doc.lines[u.line][u.col:];
		doc.curline = u.line;
		doc.curcol = u.col + len u.text;
	UndoDelete =>
		# Undo re-inserted the deleted text; redo deletes again
		doc.lines[u.line] = doc.lines[u.line][0:u.col] + doc.lines[u.line][u.col + len u.text:];
		doc.curline = u.line;
		doc.curcol = u.col;
	UndoReplace =>
		deletetext(u.line, u.col, u.text);
		insertstring(u.new);
	UndoJoinLine =>
		# Undo split the line; redo joins it back
		if(u.line + 1 < doc.nlines) {
			doc.lines[u.line] += doc.lines[u.line + 1];
			deleteline(u.line + 1);
		}
		doc.curline = u.line;
		doc.curcol = u.col;
	UndoSplitLine =>
		# Undo joined the line; redo splits again
		rest := doc.lines[u.line][u.col:];
		doc.lines[u.line] = doc.lines[u.line][0:u.col];
		insertline(u.line + 1, rest);
		doc.curline = u.line + 1;
		doc.curcol = 0;
	}
	# Push back onto undo without clearing redo
	if(doc.undocount >= MAXUNDO) {
		for(i := 0; i < MAXUNDO - 1; i++)
			doc.undostack[i] = doc.undostack[i+1];
		doc.undocount = MAXUNDO - 1;
	}
	doc.undostack[doc.undocount] = u;
	doc.undocount++;
	doc.dirty = 1;
}

# ---------- Find ----------

startfind()
{
	beginprompt(PFIND, "Find:");
}

# Find the search string after the cursor, going round to the top;
# the status line says what was found, as Charon's and wm/man's do.
findnext()
{
	if(doc.searchstr == ""){
		startfind();
		return;
	}
	if(findfrom())
		note = "Found: " + doc.searchstr + "   (Ctrl-G: next)";
	else
		note = doc.searchstr + ": not found";
}

findfrom(): int
{
	for(line := doc.curline; line < doc.nlines; line++) {
		startcol := 0;
		if(line == doc.curline)
			startcol = doc.curcol + 1;
		idx := strindex(doc.lines[line], doc.searchstr, startcol);
		if(idx >= 0) {
			doc.curline = line;
			doc.curcol = idx;
			doc.selactive = 1;
			doc.selstartline = line;
			doc.selstartcol = idx;
			doc.selendline = line;
			doc.selendcol = idx + len doc.searchstr;
			scrolltocursor();
			return 1;
		}
	}
	for(line = 0; line <= doc.curline; line++) {
		idx := strindex(doc.lines[line], doc.searchstr, 0);
		if(idx >= 0) {
			doc.curline = line;
			doc.curcol = idx;
			doc.selactive = 1;
			doc.selstartline = line;
			doc.selstartcol = idx;
			doc.selendline = line;
			doc.selendcol = idx + len doc.searchstr;
			scrolltocursor();
			return 1;
		}
	}
	return 0;
}

strindex(s, sub: string, start: int): int
{
	if(len sub == 0 || len s == 0)
		return -1;
	for(i := start; i <= len s - len sub; i++) {
		if(s[i:i+len sub] == sub)
			return i;
	}
	return -1;
}

# ---------- Replace ----------

startreplace()
{
	beginprompt(PREPLACEFIND, "Replace:");
}

doreplace(find, repl: string)
{
	if(find == "")
		return;
	# Find next occurrence from cursor and replace it
	for(line := doc.curline; line < doc.nlines; line++) {
		startcol := 0;
		if(line == doc.curline)
			startcol = doc.curcol;
		idx := strindex(doc.lines[line], find, startcol);
		if(idx >= 0) {
			replaceat(line, idx, find, repl);
			scrolltocursor();
			return;
		}
	}
	# Wrap around
	for(line = 0; line <= doc.curline; line++) {
		limit := len doc.lines[line];
		if(line == doc.curline)
			limit = doc.curcol;
		idx := strindex(doc.lines[line], find, 0);
		if(idx >= 0 && idx < limit) {
			replaceat(line, idx, find, repl);
			scrolltocursor();
			return;
		}
	}
}

# find, which is at line and col, becomes repl; the cursor is left after it.
replaceat(line, col: int, find, repl: string)
{
	pushreplace(UndoReplace, line, col, find, repl);
	deleterange(line, col, line, col + len find);
	insertstring(repl);
	doc.selactive = 0;
	doc.dirty = 1;
}

doreplaceall(find, repl: string): int
{
	if(find == "")
		return 0;
	count := 0;
	(cline, ccol) := (doc.curline, doc.curcol);
	for(line := 0; line < doc.nlines; line++) {
		col := 0;
		for(;;) {
			idx := strindex(doc.lines[line], find, col);
			if(idx < 0)
				break;
			replaceat(line, idx, find, repl);
			line = doc.curline;
			col = doc.curcol;
			count++;
		}
	}
	doc.curline = cline;
	doc.curcol = ccol;
	fixcol();
	return count;
}

# ---------- File I/O ----------

# Read path into the document; when it cannot be, the document is as it
# was and the reason is returned.
loadfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("cannot open %s: %r", path);

	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return sys->sprint("cannot stat %s: %r", path);
	if(d.mode & Sys->DMDIR)
		return path + " is a directory";

	BLEN: con 8192;
	buf := array[BLEN + Sys->UTFmax] of byte;
	content := "";
	inset := 0;
	for(;;) {
		n := sys->read(fd, buf[inset:], BLEN);
		if(n < 0)
			return sys->sprint("cannot read %s: %r", path);
		if(n == 0)
			break;
		n += inset;
		nutf := sys->utfbytes(buf, n);
		content += string buf[0:nutf];
		inset = n - nutf;
		buf[0:] = buf[nutf:n];
	}

	doc.nlines = 0;
	start := 0;
	for(i := 0; i < len content; i++) {
		if(content[i] == '\n') {
			growbuf();
			doc.lines[doc.nlines] = content[start:i];
			doc.nlines++;
			start = i + 1;
		}
	}
	growbuf();
	if(start < len content)
		doc.lines[doc.nlines] = content[start:];
	else
		doc.lines[doc.nlines] = "";
	doc.nlines++;

	doc.curline = 0;
	doc.curcol = 0;
	doc.topline = 0;
	doc.dirty = 0;
	doc.selactive = 0;
	doc.undocount = 0;
	doc.redocount = 0;
	return nil;
}

dosave()
{
	if(doc.filepath == "" || doc.foreign) {
		startsaveas();
		return;
	}
	usersave(doc.filepath);
}

# Save as the user asked, saying so if it cannot be.
usersave(path: string): int
{
	if(savefile(path))
		return 1;
	note = sys->sprint("Not saved: cannot write %s: %r", path);
	updatestatus();
	return 0;
}

savefile(path: string): int
{
	fd := sys->create(path, Sys->OWRITE, 8r664);
	if(fd == nil)
		return 0;

	err := 0;
	for(i := 0; i < doc.nlines; i++) {
		data := array of byte doc.lines[i];
		n := sys->write(fd, data, len data);
		if(n != len data) {
			err = 1;
			break;
		}
		if(i < doc.nlines - 1) {
			nl := array of byte "\n";
			n = sys->write(fd, nl, len nl);
			if(n != len nl) {
				err = 1;
				break;
			}
		}
	}
	fd = nil;

	if(err)
		return 0;

	doc.dirty = 0;
	tkclient->settitle(top, titlestr());
	postevent("save " + doc.filepath);
	return 1;
}

# The user asks the editor to go: Ctrl-Q, the menu's exit, or the window
# deleted.  As in Acme, changes not saved are refused once, saying so, and
# asking again discards them, unless the text has changed since.  Nothing
# is saved that the user did not save.
refused:	string;		# the text when it was refused, and
wasrefused := 0;

mayclose(): int
{
	if(!doc.dirty)
		return 1;
	text := getbodytext();
	if(wasrefused && text == refused)
		return 1;
	wasrefused = 1;
	refused = text;
	if(prompting){
		endprompt();
		promptkind = PNONE;
	}
	name := doc.filepath;
	if(name == "")
		name = "(new)";
	note = name + " modified: save it (Ctrl-S), or close again to discard";
	updatestatus();
	return 0;
}

# ---------- Helpers ----------

themelistener()
{
	# any write of /lib/lucifer/theme/current, Lucifer or not (lucitheme->watch)
	lt := load Lucitheme Lucitheme->PATH;
	if(lt == nil)
		return;
	c := lt->watch();
	for(;;){
		<-c;
		themech <-= 1;
	}
}

reloadcolors()
{
	loadcolors();
	if(top == nil)
		return;
	tkclient->wmctl(top, "retheme");
	tkcmds(array[] of {
		". configure -background " + c_bg,
		".main.t configure -background " + c_bg + " -foreground " + c_fg +
			" -selectbackground " + c_sel + " -selectforeground " + c_seltext,
		".status configure -background " + c_bg + " -foreground " + c_dim,
		".prompt configure -background " + c_bg + " -foreground " + c_fg,
	});
}



postnote(t: int, pid: int, note: string): int
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd == nil)
		return -1;
	if(t == 1)
		note += "grp";
	sys->fprint(fd, "%s", note);
	fd = nil;
	return 0;
}

# without the newline echo ends it with
chomp(s: string): string
{
	if(len s > 0 && s[len s - 1] == '\n')
		s = s[0:len s - 1];
	return s;
}

# what follows a command and the blank after it, its own blanks kept
argtext(cmd: string): string
{
	(op, nil) := splitfirst(cmd);
	for(i := 0; i < len cmd && (cmd[i] == ' ' || cmd[i] == '\t' || cmd[i] == '\n'); i++)
		;
	i += len op + 1;
	if(i > len cmd)
		return "";
	return cmd[i:];
}

splittab(s: string): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == '\t')
			return (s[0:i], s[i+1:]);
	}
	return (s, "");
}

splitfirst(s: string): (string, string)
{
	# Strip leading whitespace
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	s = s[i:];
	# Find first space
	for(j := 0; j < len s; j++) {
		if(s[j] == ' ' || s[j] == '\t') {
			rest := s[j+1:];
			# Strip leading whitespace from rest
			k := 0;
			while(k < len rest && (rest[k] == ' ' || rest[k] == '\t'))
				k++;
			return (s[0:j], rest[k:]);
		}
	}
	return (s, "");
}

readf(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	s := string buf[0:n];
	# Strip trailing newline
	while(len s > 0 && s[len s - 1] == '\n')
		s = s[0:len s - 1];
	return s;
}

# ---------- Real-file IPC helpers ----------
# The tick loop polls command files and writes state files so the
# Veltro editor tool can read/write the editor across namespace forks.

mkdirq(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil)
		return;
	fd = sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
}
