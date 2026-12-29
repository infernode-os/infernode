implement Ftree;

#
# wm/ftree - namespace browser and file tree viewer
#
# Browse the Inferno namespace as an expandable tree with live
# namespace metadata.  Shows bind sources, mount points, union
# directory layers, and permission flags inline.  Supports
# interactive namespace manipulation (bind, unmount).
#
# Tk UI: the flattened visible tree is a listbox (one row per node,
# indented with an expand/collapse marker), a scrollbar, and a status
# strip that doubles as the goto/bind prompt.  All non-UI logic (tree
# model, namespace parse, plumb, IPC) is toolkit-independent.
#
# Usage:
#   wm/ftree [-n] [-d] [-e|-E|-p] [root]
#   -n  start in namespace mode (annotate mount points)
#   -d  allow only opening: no copy, paste, remove, bind or unmount
#   -e  ignore exit, keep move and resize; -E ignore exit, no move or
#       resize; -p exit, but no move or resize (upstream's modes for a
#       start panel on a small touch screen)
#
# ftree runs in a name space of its own (FORKNS, as upstream's did):
# what it binds and unmounts changes what it shows, not the name space
# of the program that started it.
#
# Keyboard:
#   Up/Down      move selection
#   Left         collapse directory / move to parent
#   Right/Enter  expand directory / open file in presentation view
#   Page Up/Down scroll one screenful
#   Home/End     go to top/bottom
#   Ctrl-B       bind prompt
#   Ctrl-G       goto path prompt
#   Ctrl-N       toggle namespace annotations
#   Ctrl-U       unmount selected
#   Ctrl-Q       quit
#   r/R          refresh tree (what was open stays open)
#
# Mouse:
#   Button 1     select; click indicator to expand/collapse (the
#                indicator's target takes in the name's first letters,
#                for a finger)
#   Button 2     menu: open, copy, paste into, remove, bind,
#                unmount, expand/collapse all, refresh, goto
#   Button 3     open the file under it (plumbed), as Plan 9's look
#   Scroll wheel scroll up/down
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

include "readdir.m";
	readdir: Readdir;

include "string.m";
	str: String;

include "lucitheme.m";
include "appfs.m";

include "keyboard.m";

include "cptree.m";
	cptree: Cptree;

include "arg.m";
	arg: Arg;

include "plumbmsg.m";
	plumbmod: Plumbmsg;
	Msg: import plumbmod;

include "docengine.m";
include "docreg.m";
	docreg: Docreg;

Ftree: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Veltro IPC directory

# Fallback colours (overridden by theme)
BG:	con int 16rFFFDF6FF;
FG:	con int 16r333333FF;
DIRCOL:	con int 16r1A1A1AFF;
SELCOL:	con int 16rB4D5FEFF;
DIMCOL:	con int 16r999999FF;
MNTCOL:	con int 16r886644FF;	# mount annotation colour
DEVCOL:	con int 16r668844FF;	# device path colour

# Dimensions
MARGIN:		con 6;
INDENT:		con 16;
ICON_W:		con 14;
Tapw:		con 36;	# the expand/collapse target's least width: a fingertip's

# Key constants: keyboard.h's, as every emu driver and the native
# kernel deliver them.  They were X11 keysyms (16rFF52 for Up), which
# nothing delivers since the Tk port dropped widget.m's translation,
# so the arrow, page and home keys did nothing.
Khome:		con Keyboard->Home;
Kend:		con Keyboard->End;
Kup:		con Keyboard->Up;
Kdown:		con Keyboard->Down;
Kleft:		con Keyboard->Left;
Kright:		con Keyboard->Right;
Kpgup:		con Keyboard->Pgup;
Kpgdown:	con Keyboard->Pgdown;

# ---------- Namespace entry ----------

NsOp: adt {
	cmd:	string;		# "bind" or "mount"
	flags:	string;		# "-b", "-ac", etc. or ""
	src:	string;		# source path / device
	dst:	string;		# mount point (target)
	spec:	string;		# mount spec (or "")
};

# ---------- Tree node ----------

Node: adt {
	path:		string;
	name:		string;
	depth:		int;
	isdir:		int;
	expanded:	int;
	mode:		int;
	length:		big;
	loaded:		int;
	nchildren:	int;
	parent:		int;		# index of parent in nodes[], or -1

	# Namespace metadata
	bindsrc:	string;		# primary bind/mount source (e.g. "#c")
	bindflags:	string;		# flag string (e.g. "-b")
	bindcmd:	string;		# "bind" or "mount"
	nunion:		int;		# number of union layers (0 = not a union)
	unionlayers:	list of ref NsOp;	# union layers if > 1
	isdevice:	int;		# 1 = kernel device (#X path)

	dir:		ref Sys->Dir;	# as it was read, or nil
};

# ---------- Global state ----------

nodes:		array of ref Node;
nnodes:		int;
visible:	array of int;
nvisible:	int;

topline:	int;
vislines:	int;
selected:	int;

# Namespace state
nsops:		list of ref NsOp;	# parsed /dev/ns entries
nsmode:		int;			# 1 = show namespace annotations

# Tk host
top:		ref Toplevel;
wmctl:		chan of string;
actch:		chan of string;
themech:	chan of int;
display:	ref Display;
stderr:		ref Sys->FD;
listfont:	ref Font;		# for indicator-hit measurement (see onindicator)

# Theme colours (resolved to #rrggbbff strings for Tk)
c_bg:		string;
c_fg:		string;
c_dir:		string;
c_accent:	string;
c_selbg, c_seltext:	string;	# the theme's selection
c_dim:		string;
c_mnt:		string;
c_dev:		string;

# Listbox row font (pixels are derived by Tk)
LISTFONT:	con "/fonts/combined/go.14.font";

# Status / prompt state
prompting:	int;		# 1 while the status entry is shown
statusmsg:	string;		# transient right-hand status message

rootpath:	string;

disallow := 0;		# -d: only opening
noexit := 0;		# -e, -E: exit is ignored
cpfile := "";		# the path Copy took, for Paste into
topset := 0;		# topline was set here; else it is the listbox's view

# Prompt modes
PROMPT_NONE: con 0;
PROMPT_GOTO: con 1;
PROMPT_BIND_SRC: con 2;
PROMPT_BIND_FLAGS: con 3;
PROMPT_REMOVE: con 4;
promptmode := 0;
bindsrc_pending := "";		# stash source path during bind flow
bindtarget := "";		# the folder the bind prompt names
rmpending := "";		# the path Remove asks about

# ---------- Initialisation ----------

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	readdir = load Readdir Readdir->PATH;
	str = load String String->PATH;
	stderr = sys->fildes(2);
	# the kinds of document (only its table: no engine is loaded)
	docreg = load Docreg Docreg->PATH;
	if(docreg != nil)
		docreg->init(nil);

	if(tk == nil || tkclient == nil) {
		sys->fprint(stderr, "wm/ftree: cannot load Tk: %r\n");
		raise "fail:init";
	}
	if(readdir == nil) {
		sys->fprint(stderr, "wm/ftree: cannot load Readdir: %r\n");
		raise "fail:init";
	}

	# a name space of its own, as upstream's: binds made here change what
	# ftree shows, not its parent's name space
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);
	tkclient->init();

	# Parse arguments
	rootpath = "/";
	nsmode = 0;
	winopts := Tkclient->Appl;
	arg = load Arg Arg->PATH;
	if(arg != nil) {
		arg->init(argv);
		while((c := arg->opt()))
			case c {
			'n' =>
				nsmode = 1;
			'd' =>
				disallow = 1;
			'e' =>
				(noexit, winopts) = (1, Tkclient->Resize);
			'E' =>
				(noexit, winopts) = (1, 0);
			'p' =>
				(noexit, winopts) = (0, 0);
			* =>
				sys->fprint(stderr, "usage: wm/ftree [-n] [-d] [-e|-E|-p] [root]\n");
				raise "fail:usage";
			}
		argv = arg->argv();
	} else
		argv = tl argv;
	if(argv != nil)
		rootpath = hd argv;

	# Create the Tk toplevel
	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	(top, wmctl) = tkclient->toplevel(ctxt, "-width 480 -height 560", "ftree", winopts);
	display = top.display;

	loadcolors();

	# Action channel: widgets and bindings post tokens here.
	actch = chan[16] of string;
	tk->namechan(top, actch, "act");

	buildui();

	# Parse namespace
	nsops = nil;
	loadnamespace();

	# Initialise tree
	nodes = array[4096] of ref Node;
	nnodes = 0;
	visible = array[4096] of int;
	nvisible = 0;
	topline = 0;
	selected = 0;

	addnode(rootpath, basename(rootpath), 0, 1, -1);
	if(nnodes > 0) {
		nodes[0].expanded = 1;
		loadchildren(0);
		rebuildvisible();
	}

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	# its files, for an agent (appfs(2)); its name space changes only
	# by its own binds (FORKNS), each followed by loadnamespace
	appreqs := chan of ref Appfs->Req;
	startfs(appreqs);

	# Theme listener
	themech = chan[1] of int;
	spawn themelistener(themech);

	redraw();

	for(;;) alt {
	<-themech =>
		reloadcolors();
		redraw();
	r := <-appreqs =>
		if(r.data == nil || r.file != "ctl") {
			r.reply <-= ftreeread(r.file);
			break;
		}
		(changed, err) := ftreecmd(r.data);
		r.reply <-= err;
		if(changed)
			redraw();
	c := <-wmctl or
	c = <-top.ctxt.ctl or
	# top.wreq carries Tk window requests (menu posts create their
	# window through here); a loop that never drains it leaves every
	# posted menu mapped-and-grabbing but windowless — invisible.
	c = <-top.wreq =>
		if(noexit && c == "exit")
			c = "task";
		tkclient->wmctl(top, c);
		if(c != nil && len c > 0 && c[0] == '!')
			redraw();
	key := <-top.ctxt.kbd =>
		if(prompting) {
			# a click on the tree took the keys from the prompt
			tk->cmd(top, "focus .prompt");
			tk->keyboard(top, key);
		}
		else
			handlekey(key);
	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);
	a := <-actch =>
		handleaction(a);
		tk->cmd(top, "update");	# Tk repaints only after what it delivers
	}
}

# ---------- UI construction ----------

buildui()
{
	cmds := array[] of {
		". configure -background " + c_bg,
		"frame .main",
		"scrollbar .main.sb -command {.main.lb yview}",
		"listbox .main.lb -yscrollcommand {.main.sb set} -selectmode browse" +
			" -font " + LISTFONT +
			" -background " + c_bg +
			" -foreground " + c_fg +
			" -selectbackground " + c_selbg +
			" -selectforeground " + c_seltext,
		"pack .main.sb -side left -fill y",
		"pack .main.lb -side left -fill both -expand 1",
		"pack .main -side top -fill both -expand 1",
		"label .status -anchor w -background " + c_bg + " -foreground " + c_dim,
		"entry .prompt -background " + c_bg + " -foreground " + c_fg,
		"pack .status -side bottom -fill x",
		"pack propagate . 0",
		# selection / activation / context bindings on the listbox
		"bind .main.lb <ButtonRelease-1> {send act sel %x}",
		"bind .main.lb <Double-Button-1> {send act activate}",
		"bind .main.lb <ButtonPress-2> {send act menu %X %Y}",
		"bind .main.lb <Motion-Button-2> {}",
		# button 3 opens the row under it
		"bind .main.lb <ButtonRelease-3> {.main.lb selection clear 0 end; .main.lb selection set [.main.lb nearest %y]; send act plumb}",
		"bind .main.lb <Motion-Button-3> {}",
		# prompt entry posts its contents back to us on Return
		"bind .prompt <Key-\n> {send act promptdone}",
	};
	tkcmds(cmds);
	# Escape cancels the prompt; the ESC rune (0x1b) can't be written as a
	# Limbo string escape, so embed it with sprint.
	tk->cmd(top, sys->sprint("bind .prompt <Key-%c> {send act promptcancel}", 16r1b));
	tk->cmd(top, "update");
}

tkcmds(cmds: array of string)
{
	for(i := 0; i < len cmds; i++){
		e := tk->cmd(top, cmds[i]);
		if(e != nil && len e > 0 && e[0] == '!')
			sys->fprint(stderr, "wm/ftree: tk error %s on %s\n", e, cmds[i]);
	}
}

# ---------- Action dispatch ----------

handleaction(a: string)
{
	(nil, toks) := sys->tokenize(a, " ");
	if(toks == nil)
		return;
	tok := hd toks;
	case tok {
	"sel" =>
		syncselection();
		# A click on the expand/collapse indicator (the leading triangle
		# column) toggles the directory, matching the documented behaviour;
		# clicks on the label just select.  toks = "sel <x>".
		if(tl toks != nil && onindicator(int hd tl toks)) {
			activateselected();
			redraw();
		}
		statusmsg = "";
		ftreechanged();
		updatestatus();
	"activate" =>
		syncselection();
		activateselected();
		redraw();
	"plumb" =>
		syncselection();
		plumbselected();
	"menu" =>
		syncselection();
		buildmenu();
		tk->cmd(top, ".ctx post " + menuxyt(toks));
	"promptdone" =>
		val := tk->cmd(top, ".prompt get");
		endprompt();
		mode := promptmode;
		promptmode = PROMPT_NONE;
		handleprompt(mode, val);	# may ask again
		redraw();
	"promptcancel" =>
		endprompt();
		promptmode = PROMPT_NONE;
		redraw();
	* =>
		# context-menu items send their verb directly (mopen, mbind, ...)
		if(len tok > 0 && tok[0] == 'm')
			handlemenu(tok);
	}
}

# Pull the listbox's current selection back into `selected`.
syncselection()
{
	s := tk->cmd(top, ".main.lb curselection");
	if(s != nil && len s > 0 && s[0] >= '0' && s[0] <= '9')
		selected = int s;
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

# ---------- Context menu ----------

# Rebuild the button 2 menu for the current selection.  Items carry an
# explicit action verb (-command {send act <verb>}), so there is no
# positional index to keep in sync.
buildmenu()
{
	tk->cmd(top, "destroy .ctx");
	tk->cmd(top, "menu .ctx");
	if(selected >= 0 && selected < nvisible) {
		nd := nodes[visible[selected]];
		if(nd.isdir)
			mitem("open", "mopen");
		else
			mitem("open", "mplumb");
		if(!disallow){
			mitem("copy", "mcopy");
			if(nd.isdir && cpfile != "")
				mitem("paste into", "mpaste");
			if(visible[selected] != 0)
				mitem("remove...", "mremove");
			mitem("bind here...", "mbind");
			if(nd.isdir && nd.bindsrc != nil)
				mitem("unmount", "munmount");
		}
		if(nd.isdir) {
			mitem("expand all", "mexpandall");
			mitem("collapse all", "mcollapseall");
		}
	}
	mitem("refresh", "mrefresh");
	mitem("ns mode " + nsmodetoggle(), "mnsmode");
	mitem("goto", "mgoto");
	tk->cmd(top, ".ctx add separator");
	mitem("exit", "mexit");
}

mitem(label, verb: string)
{
	tk->cmd(top, sys->sprint(".ctx add command -label {%s} -command {send act %s}", label, verb));
}

nsmodetoggle(): string
{
	if(nsmode)
		return "off";
	return "on";
}

# Context-menu actions arrive on the action channel as bare verbs.
handlemenu(verb: string)
{
	case verb {
	"mopen" =>	activateselected(); redraw();
	"mplumb" =>	plumbselected();
	"mbind" =>	startbind();
	"mcopy" =>	copyselected();
	"mpaste" =>	pasteselected();
	"mremove" =>	startremove();
	"munmount" =>
		if(selected >= 0 && selected < nvisible)
			dounmount(nodes[visible[selected]].path);
	"mexpandall" =>	expandall();
	"mcollapseall" =>	collapseall();
	"mrefresh" =>	refreshtree();
	"mnsmode" =>	togglensmode();
	"mgoto" =>	startgoto();
	"mexit" =>	tkclient->wmctl(top, "exit");
	}
}

# ---------- Keyboard ----------

handlekey(key: int)
{
	case key {
	Kup =>
		if(selected > 0) selected--;
		scrolltoselected();
	Kdown =>
		if(selected < nvisible - 1) selected++;
		scrolltoselected();
	Kpgup =>
		selected -= vislines;
		if(selected < 0) selected = 0;
		scrolltoselected();
	Kpgdown =>
		selected += vislines;
		if(selected >= nvisible) selected = nvisible - 1;
		scrolltoselected();
	Khome =>
		selected = 0;
		topline = 0;
		topset = 1;
	Kend =>
		selected = nvisible - 1;
		scrolltoselected();
	Kright or '\n' =>
		activateselected();
	Kleft =>
		collapseselected();
	'q' & 16r1f =>
		tkclient->wmctl(top, "exit");
	'g' & 16r1f =>
		startgoto();
	'b' & 16r1f =>
		if(!disallow)
			startbind();
	'n' & 16r1f =>
		togglensmode();
	'u' & 16r1f =>
		if(!disallow)
			unmountselected();
	'q' or 'Q' =>
		tkclient->wmctl(top, "exit");
	'r' or 'R' =>
		refreshtree();
	'n' =>
		togglensmode();
	* =>
		return;
	}
	redraw();
}

handleprompt(mode: int, val: string)
{
	case mode {
	PROMPT_GOTO =>
		gotopath(val);
	PROMPT_BIND_SRC =>
		if(val != nil && len val > 0) {
			bindsrc_pending = val;
			promptmode = PROMPT_BIND_FLAGS;
			beginprompt("Flags [-b|-a|-bc]:");
		}
	PROMPT_BIND_FLAGS =>
		dobind(bindsrc_pending, bindtarget, val);
		bindsrc_pending = "";
	PROMPT_REMOVE =>
		if(val == "yes" || val == "y")
			doremove(rmpending);
		else
			setstatus("not removed");
		rmpending = "";
	}
}

# Swap the status label for the prompt entry, label it, and focus it.
beginprompt(label: string)
{
	prompting = 1;
	tk->cmd(top, ".status configure -text " + tk->quote(label));
	tk->cmd(top, ".prompt delete 0 end");
	tk->cmd(top, "pack .prompt -side bottom -fill x");
	tk->cmd(top, "focus .prompt");
	tk->cmd(top, "update");
}

# Hide the prompt entry and return focus to the tree.
endprompt()
{
	prompting = 0;
	tk->cmd(top, "pack forget .prompt");
	tk->cmd(top, "focus .main.lb");
	tk->cmd(top, "update");
}

togglensmode()
{
	nsmode = 1 - nsmode;
	if(nsmode && nsops == nil)
		loadnamespace();
	annotatenodes();
	redraw();
}

scrolltoselected()
{
	topset = 1;
	if(selected < 0)
		selected = 0;
	if(selected >= nvisible)
		selected = nvisible - 1;
	if(selected < topline)
		topline = selected;
	else if(selected >= topline + vislines)
		topline = selected - vislines + 1;
	clamptop();
}

activateselected()
{
	if(selected < 0 || selected >= nvisible)
		return;
	ni := visible[selected];
	n := nodes[ni];
	if(n.isdir) {
		if(n.expanded)
			collapse(ni);
		else
			expand(ni);
		rebuildvisible();
	} else
		openfile(n.path);
}

collapseselected()
{
	if(selected < 0 || selected >= nvisible)
		return;
	ni := visible[selected];
	n := nodes[ni];
	if(n.isdir && n.expanded) {
		collapse(ni);
		rebuildvisible();
	} else if(n.parent >= 0) {
		pi := n.parent;
		for(i := 0; i < nvisible; i++) {
			if(visible[i] == pi) {
				selected = i;
				break;
			}
		}
		scrolltoselected();
	}
}

# ---------- Opening files ----------

UIMOUNT: con "/mnt/ui";

openseq := 0;

plumbselected()
{
	if(selected < 0 || selected >= nvisible)
		return;
	ni := visible[selected];
	n := nodes[ni];
	if(n.isdir)
		activateselected();
	else
		openfile(n.path);
}

# Open a file in the Lucifer presentation view.  The primary path is the
# plumber: it is the shared route that the context panel, agents and the
# `plumb` command use too, and lucipres consumes it (plumbreceiver) into
# the presentation.  If no plumber is running we fall back to writing
# /mnt/ui directly, so a file always opens either way.
openfile(path: string)
{
	if(plumbopen(path))
		return;
	opendirect(path);
}

# Send a file-open plumb message.  Returns 1 if the plumber accepted it
# (a consumer is attached), 0 if there is no plumber or delivery failed —
# in which case the caller falls back to the direct path.
plumbopen(path: string): int
{
	if(plumbmod == nil) {
		plumbmod = load Plumbmsg Plumbmsg->PATH;
		# init(1, nil, 0): open the send fd (/chan/plumb.input) with no
		# receive port.  init(0, nil, 0) is the "server that neither sends
		# nor receives" case and returns WITHOUT opening the send fd, so a
		# later send() fails with "fd out of range" — that was the original
		# bug that made ftree's plumbing silently do nothing.
		if(plumbmod != nil && plumbmod->init(1, nil, 0) < 0)
			plumbmod = nil;
	}
	if(plumbmod == nil)
		return 0;
	msg := ref Plumbmsg->Msg("ftree", nil, dirof(path), "text", "",
		array of byte path);
	if(msg.send() < 0)
		return 0;
	setstatus("opened " + basename(path));
	redraw();
	return 1;
}

# Open a file by writing the presentation view directly via /mnt/ui.  Media
# and document types (pdf, images, markdown, mermaid) become content artifacts drawn
# by presrender; everything else opens in the editor as a presentation-zone
# app.  This is the fallback when no plumber is available.
opendirect(path: string)
{
	actid := curactid();
	if(actid < 0) {
		setstatus("no presentation activity");
		redraw();
		return;
	}

	name := basename(path);
	label := safeattrtext(name);
	ext := str->tolower(fileext(path));

	openseq++;
	id := sys->sprint("ftree-%d", openseq);

	# atype selects the artifact renderer; readcontent=1 means the data
	# field carries the file's contents rather than its path.
	# By the kinds Xenith shows as documents (docreg(2)), as lucipres
	# does a plumbed file; anything else in the editor.
	atype := "app";
	readcontent := 0;
	k: ref Docreg->Kind;
	if(docreg != nil)
		k = docreg->kind(path, nil);
	if(k != nil)
		case k.name {
		"pdf" or "image" =>
			atype = k.name;
		"markdown" or "mermaid" =>
			atype = k.name;
			readcontent = 1;
		}
	else
		case ext {
		"pdf" =>
			atype = "pdf";
		"png" or "jpg" or "jpeg" or "gif" or "bit" or "ppm" =>
			atype = "image";
		"md" or "markdown" =>
			atype = "markdown";
			readcontent = 1;
		}

	ctlpath := sys->sprint("%s/activity/%d/presentation/ctl", UIMOUNT, actid);
	if(atype == "app") {
		# The editor launches immediately when the artifact is created,
		# reading its argv from the data field at that instant.  The file
		# path must therefore ride in the create command itself (data= is a
		# terminal attribute, so it goes last); a later data-file write would
		# race the launch and the editor would open empty.
		cmd := sys->sprint("create id=%s type=app label=%s dis=/dis/wm/editor.dis data=%s", id, label, path);
		if(writestr(ctlpath, cmd) < 0) {
			setstatus(sys->sprint("open failed: %r"));
			redraw();
			return;
		}
	} else {
		cmd := sys->sprint("create id=%s type=%s label=%s", id, atype, label);
		if(writestr(ctlpath, cmd) < 0) {
			setstatus(sys->sprint("present failed: %r"));
			redraw();
			return;
		}
		# Content artifacts read their data field when rendered (after
		# center), so a separate data-file write is safe.  It carries the
		# file path (pdf/image) or, for text-rendered types, the contents.
		data := path;
		if(readcontent) {
			c := readfilestr(path);
			if(c != nil)
				data = c;
		}
		datapath := sys->sprint("%s/activity/%d/presentation/%s/data", UIMOUNT, actid, id);
		writestr(datapath, data);
	}

	# Make it the active view; the presentation view opens if not already.
	writestr(ctlpath, "center id=" + id);

	setstatus("opened " + name);
	redraw();
}

# Currently-focused presentation activity id, or -1 if unavailable.
curactid(): int
{
	s := readfilestr(UIMOUNT + "/activity/current");
	if(s == nil)
		return -1;
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == ' ' || s[len s - 1] == '\t'))
		s = s[0:len s - 1];
	if(s == "")
		return -1;
	(n, nil) := str->toint(s, 10);
	return n;
}

# Write a string to a file (truncating implicitly at offset 0).  Returns -1
# on any failure, 0 on success.
writestr(path, s: string): int
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return -1;
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		return -1;
	return 0;
}

# Read an entire file into a string, or nil on failure.
readfilestr(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	# The bytes converted whole: a rune cut by the end of one read is
	# not two bad ones
	b := array[0] of byte;
	buf := array[8192] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		nb := array[len b + n] of byte;
		nb[0:] = b;
		nb[len b:] = buf[0:n];
		b = nb;
	}
	return string b;
}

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

fileext(path: string): string
{
	for(i := len path - 1; i >= 0; i--) {
		if(path[i] == '.')
			return path[i+1:];
		if(path[i] == '/')
			break;
	}
	return "";
}

dirof(path: string): string
{
	for(i := len path - 1; i >= 0; i--) {
		if(path[i] == '/')
			return path[:i+1];
	}
	return "/";
}

# ---------- Namespace parsing ----------

loadnamespace()
{
	pid := sys->pctl(0, nil);
	nspath := sys->sprint("/prog/%d/ns", pid);
	fd := sys->open(nspath, Sys->OREAD);
	if(fd == nil)
		return;

	nsops = nil;
	raw := "";
	buf := array[4096] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		chunk := string buf[0:n];
		raw += chunk;

		# Parse line (one ns entry per read)
		(ntoks, toks) := sys->tokenize(chunk, " \n");
		if(ntoks < 2)
			continue;
		cmd := hd toks;
		toks = tl toks;

		if(cmd == "cd")
			continue;

		if(cmd != "bind" && cmd != "mount")
			continue;

		flags := "";
		if(toks != nil && len hd toks > 0 && (hd toks)[0] == '-') {
			flags = hd toks;
			toks = tl toks;
		}
		if(len toks < 2)
			continue;

		src := hd toks;
		toks = tl toks;
		dst := hd toks;
		toks = tl toks;

		# Clean up kernel decoration
		if(len src >= 2 && src[0:2] == "#/")
			src = src[2:];
		if(dst == "#M")
			dst = "/";
		else if(len dst >= 2 && dst[0:2] == "#M")
			dst = dst[2:];

		spec := "";
		if(toks != nil)
			spec = hd toks;

		op := ref NsOp(cmd, flags, src, dst, spec);
		nsops = op :: nsops;
	}

	# Reverse to preserve order
	rev: list of ref NsOp;
	for(l := nsops; l != nil; l = tl l)
		rev = hd l :: rev;
	nsops = rev;
}

# Annotate existing tree nodes with namespace metadata
annotatenodes()
{
	if(!nsmode) {
		for(i := 0; i < nnodes; i++) {
			nodes[i].bindsrc = nil;
			nodes[i].bindflags = "";
			nodes[i].bindcmd = "";
			nodes[i].nunion = 0;
			nodes[i].unionlayers = nil;
			nodes[i].isdevice = 0;
		}
		return;
	}

	# Build a map: for each destination path, collect all ns ops
	for(i := 0; i < nnodes; i++) {
		n := nodes[i];
		n.bindsrc = nil;
		n.bindflags = "";
		n.bindcmd = "";
		n.nunion = 0;
		n.unionlayers = nil;
		n.isdevice = 0;

		layers: list of ref NsOp;
		nlayers := 0;
		lastop: ref NsOp;

		for(ops := nsops; ops != nil; ops = tl ops) {
			op := hd ops;
			if(pathmatch(op.dst, n.path)) {
				layers = op :: layers;
				nlayers++;
				lastop = op;
			}
		}

		if(nlayers > 0) {
			n.bindcmd = lastop.cmd;
			n.bindsrc = lastop.src;
			n.bindflags = lastop.flags;
			n.nunion = nlayers;
			if(nlayers > 1)
				n.unionlayers = layers;

			# Detect kernel devices (#X paths)
			if(len lastop.src > 0 && lastop.src[0] == '#')
				n.isdevice = 1;
		}
	}
}

pathmatch(a, b: string): int
{
	# Normalise: strip trailing /
	if(len a > 1 && a[len a - 1] == '/')
		a = a[:len a - 1];
	if(len b > 1 && b[len b - 1] == '/')
		b = b[:len b - 1];
	return a == b;
}

# ---------- Namespace operations ----------

startbind()
{
	if(selected < 0 || selected >= nvisible)
		return;
	ni := visible[selected];
	n := nodes[ni];
	target := n.path;
	if(!n.isdir)
		target = dirof(n.path);
	bindtarget = target;
	promptmode = PROMPT_BIND_SRC;
	beginprompt("Bind src (onto " + target + "):");
}

startgoto()
{
	promptmode = PROMPT_GOTO;
	beginprompt("Path:");
}

# nil, or why not
dobind(src, target, flagstr: string): string
{
	err: string;
	flags := Sys->MREPL;
	for(i := 0; i < len flagstr; i++) {
		case flagstr[i] {
		'b' =>	flags |= Sys->MBEFORE;
		'a' =>	flags |= Sys->MAFTER;
		'c' =>	flags |= Sys->MCREATE;
		}
	}
	rc := sys->bind(src, target, flags);
	if(rc < 0) {
		err = sys->sprint("bind failed: %r");
		setstatus(err);
	} else {
		setstatus(sys->sprint("bound %s on %s", src, target));
		# Refresh namespace and tree: the folder bound on, if shown
		loadnamespace();
		for(ni := 0; ni < nnodes; ni++)
			if(pathmatch(nodes[ni].path, target)) {
				refreshsubtree(ni);
				break;
			}
		annotatenodes();
	}
	redraw();
	return err;
}

unmountselected()
{
	if(selected < 0 || selected >= nvisible)
		return;
	ni := visible[selected];
	n := nodes[ni];
	if(!n.isdir || n.bindsrc == nil) {
		setstatus("no mount to remove");
		redraw();
		return;
	}
	dounmount(n.path);
}

# nil, or why not
dounmount(path: string): string
{
	err: string;
	rc := sys->unmount(nil, path);
	if(rc < 0) {
		err = sys->sprint("unmount %s: %r", path);
		setstatus(err);
	} else {
		setstatus("unmounted " + path);
		loadnamespace();
		refreshtree();
		annotatenodes();
	}
	redraw();
	return err;
}

# ---------- Copy, paste, remove (upstream's) ----------

copyselected()
{
	if(disallow || selected < 0 || selected >= nvisible)
		return;
	cpfile = nodes[visible[selected]].path;
	setstatus("copy " + basename(cpfile) + ": paste into a folder");
	redraw();
}

# Copy what Copy took into the selected folder, with cptree, upstream's
# copier: a folder whole.
pasteselected()
{
	if(disallow || cpfile == "" || selected < 0 || selected >= nvisible)
		return;
	ni := visible[selected];
	n := nodes[ni];
	if(!n.isdir)
		return;
	if(cptree == nil){
		cptree = load Cptree Cptree->PATH;
		if(cptree == nil){
			setstatus(sys->sprint("cannot load %s: %r", Cptree->PATH));
			redraw();
			return;
		}
		cptree->init();
	}
	progressch := chan of string;
	warningch := chan of (string, chan of int);
	finishedch := chan of string;
	spawn cptree->copyproc(cpfile, n.path, progressch, warningch, finishedch);
	nwarn := 0;
	warned := "";
loop:	for(;;) alt {
	m := <-progressch =>
		setstatus(m);
	(m, r) := <-warningch =>
		if(nwarn++ == 0)
			warned = m;
		r <-= 1;
	m := <-finishedch =>
		# what was not copied is said, not lost behind the end
		if(m == nil && nwarn > 0) {
			m = "not all copied: " + warned;
			if(nwarn > 1)
				m += sys->sprint(" (and %d more)", nwarn - 1);
		}
		setstatus(m);
		break loop;
	}
	refreshsubtree(ni);
	redraw();
}

startremove()
{
	if(disallow || selected < 0 || selected >= nvisible || visible[selected] == 0)
		return;
	rmpending = nodes[visible[selected]].path;
	promptmode = PROMPT_REMOVE;
	beginprompt("Remove " + rmpending + " and all in it? Type yes:");
}

doremove(path: string)
{
	if(disallow || path == "" || path == rootpath)
		return;
	e := rmtree(path);
	if(e != nil)
		setstatus("remove: " + e);
	else
		setstatus("removed " + basename(path));
	if(path == cpfile)
		cpfile = "";
	# the folder it was in, read again
	for(i := 0; i < nnodes; i++)
		if(nodes[i].path == path){
			if(nodes[i].parent >= 0)
				refreshsubtree(nodes[i].parent);
			break;
		}
	rebuildvisible();
	redraw();
}

# Remove path, a folder with all in it
rmtree(path: string): string
{
	if(sys->remove(path) >= 0)
		return nil;
	e := sys->sprint("%r");
	(ok, d) := sys->stat(path);
	if(ok < 0 || (d.mode & Sys->DMDIR) == 0)
		return e;
	(dirs, n) := readdir->init(path, Readdir->NONE|Readdir->COMPACT);
	for(i := 0; i < n; i++){
		if((e = rmtree(joinpath(path, dirs[i].name))) != nil)
			return e;
	}
	if(sys->remove(path) < 0)
		return sys->sprint("%r");
	return nil;
}

# ---------- Tree operations ----------

addnode(path, name: string, depth, isdir, parent: int): int
{
	if(nnodes >= len nodes) {
		newnodes := array[len nodes * 2] of ref Node;
		newnodes[0:] = nodes;
		nodes = newnodes;
	}
	n := ref Node(path, name, depth, isdir, 0, 0, big 0, 0, 0, parent,
		nil, "", "", 0, nil, 0, nil);
	idx := nnodes;
	nodes[idx] = n;
	nnodes++;
	return idx;
}

loadchildren(pi: int)
{
	p := nodes[pi];
	if(p.loaded)
		return;
	p.loaded = 1;

	(dirs, n) := readdir->init(p.path, Readdir->NAME);
	if(n <= 0)
		return;

	insert := pi + 1;
	for(i := pi + 1; i < nnodes; i++) {
		if(nodes[i].depth <= p.depth)
			break;
		insert = i + 1;
	}

	count := n;
	if(nnodes + count > len nodes) {
		newnodes := array[(nnodes + count) * 2] of ref Node;
		newnodes[0:] = nodes[0:nnodes];
		nodes = newnodes;
	}
	if(insert < nnodes) {
		for(i := nnodes - 1; i >= insert; i--)
			nodes[i + count] = nodes[i];
		# Fix parent indices that shifted
		for(i = 0; i < nnodes + count; i++) {
			if(i >= insert && i < insert + count)
				continue;
			if(nodes[i] != nil && nodes[i].parent >= insert)
				nodes[i].parent += count;
		}
	}

	j := insert;
	# Directories first
	for(i = 0; i < n; i++) {
		d := dirs[i];
		if(d.mode & Sys->DMDIR) {
			childpath := joinpath(p.path, d.name);
			nodes[j] = ref Node(childpath, d.name, p.depth + 1,
				1, 0, d.mode, big d.length, 0, 0, pi,
				nil, "", "", 0, nil, 0, d);
			j++;
		}
	}
	# Then files
	for(i = 0; i < n; i++) {
		d := dirs[i];
		if(!(d.mode & Sys->DMDIR)) {
			childpath := joinpath(p.path, d.name);
			nodes[j] = ref Node(childpath, d.name, p.depth + 1,
				0, 0, d.mode, big d.length, 0, 0, pi,
				nil, "", "", 0, nil, 0, d);
			j++;
		}
	}
	nnodes += count;
	p.nchildren = count;

	if(nsmode)
		annotatenodes();
}

joinpath(dir, name: string): string
{
	if(dir == "/")
		return "/" + name;
	return dir + "/" + name;
}

expand(ni: int)
{
	n := nodes[ni];
	if(!n.isdir)
		return;
	if(!n.loaded)
		loadchildren(ni);
	n.expanded = 1;
}

collapse(ni: int)
{
	n := nodes[ni];
	if(!n.isdir)
		return;
	for(i := ni + 1; i < nnodes; i++) {
		if(nodes[i].depth <= n.depth)
			break;
		if(nodes[i].isdir)
			nodes[i].expanded = 0;
	}
	n.expanded = 0;
}

expandall()
{
	if(selected < 0 || selected >= nvisible)
		return;
	ni := visible[selected];
	expandsubtree(ni);
	rebuildvisible();
	redraw();
}

expandsubtree(ni: int)
{
	n := nodes[ni];
	if(!n.isdir)
		return;
	expand(ni);
	for(i := ni + 1; i < nnodes; i++) {
		if(nodes[i].depth <= n.depth)
			break;
		# a folder that is one of those it is in has no bottom
		if(nodes[i].isdir && !inself(i))
			expand(i);
	}
}

# Is the folder one of those it is in (a link or a bind to one)?
inself(ni: int): int
{
	d := nodes[ni].dir;
	if(d == nil)
		return 0;
	for(pi := nodes[ni].parent; pi >= 0; pi = nodes[pi].parent) {
		p := nodes[pi].dir;
		if(p == nil) {
			(ok, sd) := sys->stat(nodes[pi].path);
			if(ok < 0)
				continue;
			p = nodes[pi].dir = ref sd;
		}
		if(p.qid.path == d.qid.path && p.dtype == d.dtype && p.dev == d.dev)
			return 1;
	}
	return 0;
}

collapseall()
{
	for(i := 0; i < nnodes; i++) {
		if(nodes[i].isdir && i > 0)
			nodes[i].expanded = 0;
	}
	selected = 0;
	topline = 0;
	rebuildvisible();
	redraw();
}

refreshtree()
{
	selpath := "";
	if(selected >= 0 && selected < nvisible)
		selpath = nodes[visible[selected]].path;
	# what was open is read again and open again, not collapsed
	open: list of string;
	for(i := 1; i < nnodes; i++)
		if(nodes[i].isdir && nodes[i].expanded)
			open = nodes[i].path :: open;

	nnodes = 0;
	addnode(rootpath, basename(rootpath), 0, 1, -1);
	if(nnodes > 0) {
		nodes[0].expanded = 1;
		nodes[0].loaded = 0;
		loadchildren(0);
		# a node opened inserts its children after it, so one pass in
		# order opens the open ones' open children too
		for(i = 1; i < nnodes; i++)
			if(nodes[i].isdir && member(nodes[i].path, open))
				expand(i);
		rebuildvisible();
	}

	loadnamespace();
	annotatenodes();

	selected = 0;
	for(i = 0; i < nvisible; i++) {
		if(nodes[visible[i]].path == selpath) {
			selected = i;
			break;
		}
	}
	scrolltoselected();
	redraw();
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

refreshsubtree(ni: int)
{
	n := nodes[ni];
	if(!n.isdir)
		return;
	# Mark as unloaded so next expand re-reads
	n.loaded = 0;
	n.nchildren = 0;
	# Remove children from nodes array
	first := ni + 1;
	last := first;
	for(i := first; i < nnodes; i++) {
		if(nodes[i].depth <= n.depth)
			break;
		last = i + 1;
	}
	count := last - first;
	if(count > 0) {
		for(i := last; i < nnodes; i++) {
			nodes[i - count] = nodes[i];
			if(nodes[i - count].parent >= last)
				nodes[i - count].parent -= count;
		}
		nnodes -= count;
	}
	# Re-expand if it was expanded
	if(n.expanded) {
		n.expanded = 0;
		expand(ni);
	}
	rebuildvisible();
}

rebuildvisible()
{
	if(nnodes > len visible)
		visible = array[nnodes * 2] of int;
	nvisible = 0;
	for(i := 0; i < nnodes; i++) {
		vis := 1;
		pi := nodes[i].parent;
		while(pi >= 0) {
			if(!nodes[pi].expanded) {
				vis = 0;
				break;
			}
			pi = nodes[pi].parent;
		}
		if(vis) {
			if(nvisible >= len visible) {
				newvis := array[len visible * 2] of int;
				newvis[0:] = visible[0:nvisible];
				visible = newvis;
			}
			visible[nvisible] = i;
			nvisible++;
		}
	}
	if(selected >= nvisible)
		selected = nvisible - 1;
	if(selected < 0 && nvisible > 0)
		selected = 0;
}

# ---------- Rendering ----------

# True when pixel x (relative to the listbox) falls on the leading
# expand/collapse indicator column of the currently selected directory row.
# The row is `indent (2 spaces/depth) + marker (triangle + space) + name`
# in a proportional font, so measure the indent+marker width with the same
# font.  Non-directories and out-of-range selections never match.
onindicator(x: int): int
{
	if(selected < 0 || selected >= nvisible)
		return 0;
	n := nodes[visible[selected]];
	if(!n.isdir)
		return 0;
	if(listfont == nil && top != nil)
		listfont = Font.open(top.display, LISTFONT);
	if(listfont == nil)
		return 0;
	indent := "";
	for(j := 0; j < n.depth; j++)
		indent += "  ";
	start := listfont.width(indent);
	w := start + listfont.width(sys->sprint("%c ", 16r25B8));
	# +4px tolerance for the listbox border/inset ahead of the text origin.
	w += 4;
	# A finger needs more than the triangle: it is some 14 pixels
	# wide, under 3mm on the Pi's 7" panel, and a tap there almost
	# never landed on it, so a directory could not be opened by touch.
	# The target is at least Tapw wide from where the triangle starts,
	# taking the first letters of the name; the rest of it selects.
	if(w < start + Tapw)
		w = start + Tapw;
	return x <= w;
}

# A tree row rendered as listbox text: depth indent, an expand/collapse
# marker for directories, the name (with a trailing "/" for dirs), and a
# right-padded annotation (namespace source or file size).
rowtext(n: ref Node): string
{
	indent := "";
	for(j := 0; j < n.depth; j++)
		indent += "  ";
	# Filled disclosure triangles (▸ collapsed, ▾ expanded), matching the
	# original tree's drawn arrows — not ASCII '>' / 'V'.  Built via %c so
	# the codepoint is explicit rather than relying on source UTF-8.
	marker := "  ";
	if(n.isdir) {
		if(n.expanded)
			marker = sys->sprint("%c ", 16r25BE);	# ▾
		else
			marker = sys->sprint("%c ", 16r25B8);	# ▸
	}
	name := n.name;
	if(n.isdir && name != "/")
		name += "/";
	row := indent + marker + name;
	annot := "";
	if(nsmode && n.bindsrc != nil)
		annot = nsannotation(n);
	else if(!n.isdir && n.length >= big 0)
		annot = fmtsize(n.length);
	if(annot != "")
		row += "    " + annot;
	return row;
}

# Recompute vislines (a screenful) from the listbox's pixel height, for
# PgUp/PgDn paging and the IPC state file.
recalcvislines()
{
	ah := int tk->cmd(top, ".main.lb cget -actheight");
	rowpx := 16;		# approximate row height for the 14pt font
	if(ah > 0)
		vislines = ah / rowpx;
	if(vislines < 1)
		vislines = 1;
}

# Rebuild the listbox contents from the visible[] list and reflect the
# current selection and status.  Cheap enough to run on every change.
#
# The view stays where it was: where the user scrolled it (the wheel,
# the scroll bar), unless something here set topline (the keys, goto,
# the agent's scroll), in which case it moves there.  The agent's
# state and view files are written each time, so they say what is
# shown; they were written only on a click.
#
redraw()
{
	if(top == nil)
		return;
	if(!topset){
		(n, nil) := str->toint(tk->cmd(top, ".main.lb nearest 0"), 10);
		topline = n;
	}
	topset = 0;
	tk->cmd(top, ".main.lb delete 0 end");
	for(i := 0; i < nvisible; i++)
		tk->cmd(top, ".main.lb insert end " + tk->quote(rowtext(nodes[visible[i]])));
	recalcvislines();
	clamptop();
	tk->cmd(top, sys->sprint(".main.lb yview %d", topline));
	if(selected >= 0 && selected < nvisible) {
		tk->cmd(top, ".main.lb selection clear 0 end");
		tk->cmd(top, sys->sprint(".main.lb selection set %d", selected));
	}
	updatestatus();
	tk->cmd(top, "update");
	ftreechanged();
}

# Status strip: selected path on the left, item count / bind info / a
# transient message on the right.
updatestatus()
{
	if(prompting)
		return;
	left := rootpath;
	right := sys->sprint("%d items", nvisible);
	if(selected >= 0 && selected < nvisible) {
		nd := nodes[visible[selected]];
		left = nd.path;
		if(nsmode && nd.bindsrc != nil)
			right = nd.bindcmd + " " + nd.bindflags + " " + nd.bindsrc;
	}
	if(statusmsg != "")
		right = statusmsg;
	tk->cmd(top, ".status configure -text " + tk->quote(left + "    -    " + right));
}

# Set a transient right-hand status message.
setstatus(s: string)
{
	statusmsg = s;
	updatestatus();
}

nsannotation(n: ref Node): string
{
	if(n.bindsrc == nil)
		return "";
	s := "";
	if(n.nunion > 1)
		s += "[+" + string (n.nunion - 1) + "] ";
	# Show source: trim long paths
	src := n.bindsrc;
	if(len src > 20)
		src = ".." + src[len src - 18:];
	flags := "";
	if(n.bindflags != nil && len n.bindflags > 0)
		flags = n.bindflags + " ";
	s += flags + src;
	return s;
}

fmtsize(n: big): string
{
	if(n < big 1024)
		return sys->sprint("%bd", n);
	if(n < big 1048576)
		return sys->sprint("%bdK", n / big 1024);
	if(n < big 1073741824)
		return sys->sprint("%bdM", n / big 1048576);
	return sys->sprint("%bdG", n / big 1073741824);
}

# ---------- Navigation ----------

# nil, or why not
gotopath(path: string): string
{
	if(path == nil || len path == 0)
		return nil;
	(ok, d) := sys->stat(path);
	if(ok < 0) {
		setstatus(path + ": not found");
		return path + ": not found";
	}
	if(!(d.mode & Sys->DMDIR)) {
		openfile(path);
		return nil;
	}
	rootpath = path;
	nnodes = 0;
	addnode(rootpath, basename(rootpath), 0, 1, -1);
	if(nnodes > 0) {
		nodes[0].expanded = 1;
		loadchildren(0);
		rebuildvisible();
	}
	loadnamespace();
	annotatenodes();
	selected = 0;
	topline = 0;
	topset = 1;
	tkclient->settitle(top, "ftree — " + rootpath);
	return nil;
}

# ---------- Helpers ----------

clamptop()
{
	max := nvisible - vislines;
	if(max < 0)
		max = 0;
	if(topline > max)
		topline = max;
	if(topline < 0)
		topline = 0;
}

basename(path: string): string
{
	if(path == "/")
		return "/";
	for(i := len path - 1; i >= 0; i--) {
		if(path[i] == '/') {
			if(i < len path - 1)
				return path[i+1:];
		}
	}
	return path;
}

# ---------- Colour management ----------

col(v: int): string
{
	return sys->sprint("#%06xff", v & 16rFFFFFF);
}

loadcolors()
{
	lucitheme := load Lucitheme Lucitheme->PATH;
	if(lucitheme != nil) {
		th := lucitheme->gettheme();
		c_bg = col(th.editbg >> 8);
		c_fg = col(th.edittext >> 8);
		c_dir = col(th.text >> 8);
		c_accent = col(th.accent >> 8);
		c_selbg = col(th.selbg >> 8);
		c_seltext = col(th.seltext >> 8);
		c_dim = col(th.dim >> 8);
		c_mnt = col(th.yellow >> 8);
		c_dev = col(th.green >> 8);
	} else {
		# fallback cons are 0xRRGGBBAA; col() wants 0x00RRGGBB
		c_bg = col(BG >> 8);
		c_fg = col(FG >> 8);
		c_dir = col(DIRCOL >> 8);
		c_accent = col(SELCOL >> 8);
		c_selbg = col(SELCOL >> 8);
		c_seltext = col(BG >> 8);
		c_dim = col(DIMCOL >> 8);
		c_mnt = col(MNTCOL >> 8);
		c_dev = col(DEVCOL >> 8);
	}
}

# Re-resolve theme colours and re-apply them to the live widgets.
reloadcolors()
{
	loadcolors();
	if(top == nil)
		return;
	tkclient->wmctl(top, "retheme");
	tkcmds(array[] of {
		". configure -background " + c_bg,
		".main.lb configure -background " + c_bg + " -foreground " + c_fg +
			" -selectbackground " + c_selbg + " -selectforeground " + c_seltext,
		".status configure -background " + c_bg + " -foreground " + c_dim,
		".prompt configure -background " + c_bg + " -foreground " + c_fg,
	});
}


# ---------- Theme listener ----------

themelistener(ch: chan of int)
{
	# any write of /lib/lucifer/theme/current, Lucifer or not (lucitheme->watch)
	lt := load Lucitheme Lucitheme->PATH;
	if(lt == nil)
		return;
	c := lt->watch();
	for(;;){
		<-c;
		ch <-= 1;
	}
}


# ---------- Its files, for an agent (appfs(2)) ----------
#
# ctl, state and view, served and posted as #sftree/fs: read from the
# tree as it is shown, a command done when its write returns (a refused
# one the write's error).  ftree's ctl binds in ftree's own name space.

appfs: Appfs;
appfstether: ref Sys->FD;	# the files go with it

startfs(appreqs: chan of ref Appfs->Req)
{
	appfs = load Appfs Appfs->PATH;
	if(appfs == nil || appfs->init() != nil) {
		appfs = nil;
		return;
	}
	err: string;
	(nil, appfstether, err) = appfs->serve("ftree", array[] of {"ctl", "state", "view"}, appreqs);
	if(err != nil) {
		sys->fprint(stderr, "ftree: serve: %s\n", err);
		appfs = nil;
	}
}

# what is shown changed
ftreechanged()
{
	if(appfs != nil)
		appfs->event("changed");
}



ftreeread(file: string): string
{
	state := sys->sprint("root %s\n", rootpath);
	state += sys->sprint("nsmode %d\n", nsmode);
	if(selected >= 0 && selected < nvisible) {
		nd := nodes[visible[selected]];
		state += sys->sprint("selected %s\n", nd.path);
		if(nsmode && nd.bindsrc != nil)
			state += sys->sprint("bindsrc %s\n", nd.bindsrc);
	}
	state += sys->sprint("items %d\n", nvisible);
	state += sys->sprint("topline %d\n", topline);
	state += sys->sprint("visible %d\n", vislines);

	# Plain text listing for AI context
	view := sys->sprint("File tree: %s", rootpath);
	if(nsmode)
		view += " [ns mode]";
	view += "\n";
	view += sys->sprint("Items %d-%d of %d\n\n", topline + 1,
		min(topline + vislines, nvisible), nvisible);
	end := topline + vislines;
	if(end > nvisible)
		end = nvisible;
	for(i := topline; i < end; i++) {
		ni := visible[i];
		n := nodes[ni];
		indent := "";
		for(j := 0; j < n.depth; j++)
			indent += "  ";
		marker := "";
		if(n.isdir) {
			if(n.expanded)
				marker = "v ";
			else
				marker = "> ";
		} else
			marker = "  ";
		sel := "";
		if(i == selected)
			sel = "* ";
		view += sel + indent + marker + n.name;
		if(n.isdir && n.name != "/")
			view += "/";
		if(nsmode && n.bindsrc != nil) {
			view += "  <- " + n.bindsrc;
			if(n.nunion > 1)
				view += " [+" + string (n.nunion - 1) + "]";
			if(n.bindflags != nil && len n.bindflags > 0)
				view += " " + n.bindflags;
		} else if(!n.isdir && n.length >= big 0) {
			view += "  " + fmtsize(n.length);
		}
		view += "\n";
	}

	case file {
	"state" =>
		return state;
	"view" =>
		return view;
	}
	return "";
}


# A command from ctl: whether what is shown changed, and nil or why it
# was refused.
ftreecmd(cmd: string): (int, string)
{
	(nil, toks) := sys->tokenize(cmd, " \t\n");
	if(toks == nil)
		return (0, "usage: cd|select|expand|collapse|refresh|nsmode|bind|unmount|scroll");

	verb := hd toks;
	toks = tl toks;

	case verb {
	"cd" or "goto" =>
		if(toks == nil)
			return (0, "usage: " + verb + " ...");
		return (1, gotopath(hd toks));
	"select" =>
		if(toks == nil)
			return (0, "usage: " + verb + " ...");
		path := hd toks;
		for(i := 0; i < nvisible; i++) {
			if(nodes[visible[i]].path == path) {
				selected = i;
				scrolltoselected();
				return (1, nil);
			}
		}
		return (0, "not shown: " + path);
	"expand" =>
		if(selected >= 0 && selected < nvisible) {
			ni := visible[selected];
			if(nodes[ni].isdir) {
				expand(ni);
				rebuildvisible();
				return (1, nil);
			}
		}
	"collapse" =>
		if(selected >= 0 && selected < nvisible) {
			ni := visible[selected];
			if(nodes[ni].isdir) {
				collapse(ni);
				rebuildvisible();
				return (1, nil);
			}
		}
	"refresh" =>
		refreshtree();
		return (1, nil);
	"nsmode" =>
		togglensmode();
		return (1, nil);
	"bind" =>
		if(disallow || len toks < 2)
			return (0, ftreerefusal(verb));
		src := hd toks;
		toks = tl toks;
		target := hd toks;
		flagstr := "";
		if(toks != nil) {
			toks = tl toks;
			if(toks != nil)
				flagstr = hd toks;
		}
		# Select target, if it is shown
		for(i := 0; i < nvisible; i++) {
			if(nodes[visible[i]].path == target) {
				selected = i;
				break;
			}
		}
		return (1, dobind(src, target, flagstr));
	"unmount" =>
		if(disallow || toks == nil)
			return (0, ftreerefusal(verb));
		return (1, dounmount(hd toks));
	"scroll" =>
		if(toks == nil)
			return (0, "usage: " + verb + " ...");
		case hd toks {
		"up" =>
			topline -= vislines;
			clamptop();
		"down" =>
			topline += vislines;
			clamptop();
		"top" =>
			topline = 0;
			selected = 0;
		"bottom" =>
			topline = nvisible - vislines;
			clamptop();
			selected = nvisible - 1;
		* =>
			return (0, "usage: " + verb + " ...");
		}
		topset = 1;
		return (1, nil);
	}
	return (0, verb + ": nothing selected, or not a folder");
}


ftreerefusal(verb: string): string
{
	if(disallow)
		return verb + ": not allowed (ftree -d)";
	return "usage: bind src target [flags], unmount path";
}

min(a, b: int): int
{
	if(a < b) return a;
	return b;
}
