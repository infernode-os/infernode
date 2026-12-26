implement Dialog;

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Font, Screen, Rect, Point: import draw;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include "tkclient.m";
	tkclient: Tkclient;

include "lucitheme.m";

include "icon.m";
	icon: Icon;

include "dialog.m";

init(): string
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	tkclient->init();
	return nil;
}

STEP: con 20;

#
# The dialog's icon.  Callers name one of Tk's old bitmaps, perhaps with a
# colour ("error -fg red", "warning -fg yellow", "info", "question"); it is
# drawn as icon(2)'s glyph for it, in the theme's red, yellow or accent.
# A name not among them shows none.
#
setico(t: ref Toplevel, w, ico: string, size: int)
{
	(nil, l) := sys->tokenize(ico, " \t");
	if(l == nil)
		return;
	glyph: string;
	th: ref Lucitheme->Theme;
	lt := load Lucitheme Lucitheme->PATH;
	if(lt != nil)
		th = lt->gettheme();
	colour := int 16rCCCCCCFF;
	case hd l {
	"error" =>
		glyph = "alert-circle";
		if(th != nil)
			colour = th.red;
	"warning" or "caution" =>
		glyph = "alert-triangle";
		if(th != nil)
			colour = th.yellow;
	"info" =>
		glyph = "info-circle";
		if(th != nil)
			colour = th.accent;
	"question" or "questhead" =>
		glyph = "help-circle";
		if(th != nil)
			colour = th.accent;
	* =>
		return;
	}
	if(icon == nil){
		icon = load Icon Icon->PATH;
		if(icon != nil && icon->init(t.display) != nil)
			icon = nil;
	}
	if(icon == nil)
		return;
	name := "Dialog" + glyph;
	if(icon->tkimage(t, name, glyph, size, colour) == nil)
		cmd(t, w + " configure -image " + name);
}

#
# find upper left corner for subsidiary child window (always at constant
# position relative to parent)
#
localgeom(im: ref Draw->Image): string
{
	if (im == nil)
		return nil;

	return sys->sprint("-x %d -y %d", im.r.min.x+STEP, im.r.min.y+STEP);
}

tkcmds(top: ref Tk->Toplevel, a: array of string)
{
	n := len a;
	for(i := 0; i < n; i++)
		tk->cmd(top, a[i]);
}

dialog_config := array[] of {
	"label .top.ico",
	"label .top.msg",
	"frame .top -relief raised -bd 1",
	"frame .bot -relief raised -bd 1",
	"pack .top.ico -side left -padx 10 -pady 10",
	"pack .top.msg -side left -expand 1 -fill both -padx 10 -pady 10",
	"pack .Wm_t .top .bot -side top -fill both",
	"focus ."
};

prompt(ctxt: ref Draw->Context,
	parent: ref Draw->Image,
	ico: string,
	title:string,
	msg: string,
	dflt: int,
	labs : list of string): int
{
	where := localgeom(parent);

	(t, tc) := tkclient->toplevel(ctxt, where, title, Tkclient->Popup);

	d := chan of string;
	tk->namechan(t, d, "d");

	tkcmds(t, dialog_config);
	cmd(t, ".top.msg configure -text '" + msg);
	if (ico != nil)
		setico(t, ".top.ico", ico, 32);

	n := len labs;
	for(i := 0; i < n; i++) {
		cmd(t, "button .bot.button" +
				string(i) + " -command {send d " +
				string(i) + "} -text '" + hd labs);

		if(i == dflt) {
			cmd(t, "frame .bot.default -relief sunken -bd 1");
			cmd(t, "pack .bot.default -side left -expand 1 -padx 10 -pady 8");
			cmd(t, "pack .bot.button" + string i +
				" -in .bot.default -side left -padx 10 -pady 8 -ipadx 8 -ipady 4");
		}
		else
			cmd(t, "pack .bot.button" + string i +
				" -side left -expand 1 -padx 10 -pady 10 -ipadx 8 -ipady 4");
		labs = tl labs;
	}

	if(dflt >= 0)
		cmd(t, "bind . <Key-\n> {send d " + string dflt + "}");

	e := cmd(t, "variable lasterror");
	if(e != "") {
		sys->fprint(sys->fildes(2), "Dialog error: %s\n", e);
		return dflt;
	}
	tkclient->onscreen(t, nil);
	tkclient->startinput(t, "kbd" :: "ptr" :: nil);
	cmd(t, "update");

	for(;;) alt {
	c := <-t.ctxt.kbd =>
		tk->keyboard(t, c);
	p := <-t.ctxt.ptr =>
		tk->pointer(t, *p);
	c := <-t.ctxt.ctl or
	c = <-t.wreq =>
		if(c == "exit")		# the box deleted, not the program
			return dflt;
		tkclient->wmctl(t, c);
	ans := <-d =>
		return int ans;
	tcs := <-tc =>
		if(tcs == "exit")
			return dflt;
		tkclient->wmctl(t, tcs);
	}

}

#
# Something the user is told and need not answer: a strip along the
# bottom of the window, which moves the rest up and covers nothing.  It
# is Tk's alone (Dismiss destroys it), so the caller returns at once and
# its window goes on working.  They take half the window at most: the
# oldest go for a new one, and one that needs more than that is given a
# box of its own, which waits for nobody either.
#
notice(ctxt: ref Draw->Context, t: ref Toplevel, ico, title, msg: string)
{
	if(title != nil)
		msg = title + ": " + msg;

	# the strips are .Dlg0, .Dlg1, ... the oldest first here
	next := 0;
	for(l := strips(t); l != nil; l = tl l){
		if(squash(tk->cmd(t, hd l + ".m cget -text")) == squash(msg))
			return;
		next = int (hd l)[4:] + 1;
	}
	w := ".Dlg" + string next;
	if(!strip(t, w, ico, msg, 0, ("Dismiss", "destroy " + w + "; update") :: nil))
		spawn box(ctxt, t.image, ico, title, msg);
}

box(ctxt: ref Draw->Context, parent: ref Draw->Image, ico, title, msg: string)
{
	prompt(ctxt, parent, ico, title, msg, 0, "Dismiss" :: nil);
}

#
# A question in such a strip, one at a time: the caller goes on with its
# window's events, and with the channel's one message, whenever it
# comes, calls answer.
#
ask(ctxt: ref Draw->Context, t: ref Toplevel, ico, msg: string, entry: int, labs: list of string): chan of string
{
	c := chan[1] of string;
	tk->namechan(t, c, "Ask");
	if(member(".Ask", tk->cmd(t, "pack slaves .")))
		cmd(t, "destroy .Ask");
	n := 0;
	b: list of (string, string);
	for(l := labs; l != nil; l = tl l)
		b = (hd l, "send Ask " + string n++) :: b;
	m := msg;
	if(entry)
		m += ":";
	if(!strip(t, ".Ask", ico, m, entry, b)){
		spawn askbox(ctxt, t.image, ico, msg, entry, labs, c);
		return c;
	}
	if(entry){
		cmd(t, "bind .Ask.e <Key-\n> {send Ask 0}");
		cmd(t, "bind .Ask.e <Key-\u001b> {send Ask " + string (n-1) + "}");
		cmd(t, "focus .Ask.e; update");
	}
	return c;
}

askbox(ctxt: ref Draw->Context, parent: ref Draw->Image, ico, msg: string, entry: int, labs: list of string, c: chan of string)
{
	last := len labs - 1;
	if(!entry){
		c <-= string prompt(ctxt, parent, ico, nil, msg, last, labs);
		return;
	}
	s := getstring(ctxt, parent, msg);
	if(s == nil)
		c <-= string last;
	else
		c <-= "0 " + s;
}

# The button chosen, and what was typed; the strip goes.
answer(t: ref Toplevel, a: string): (int, string)
{
	for(i := 0; i < len a; i++)
		if(a[i] == ' ')
			return (int a[0:i], a[i+1:]);	# askbox's
	s: string;
	if(member(".Ask", tk->cmd(t, "pack slaves ."))){
		if(member(".Ask.e", tk->cmd(t, "pack slaves .Ask")))
			s = tk->cmd(t, ".Ask.e get");
		cmd(t, "destroy .Ask; update");
	}
	return (int a, s);
}

member(w, l: string): int
{
	(nil, f) := sys->tokenize(l, " ");
	for(; f != nil; f = tl f)
		if(hd f == w)
			return 1;
	return 0;
}

# notice's strips in the window, oldest first
strips(t: ref Toplevel): list of string
{
	r: list of string;
	(nil, l) := sys->tokenize(tk->cmd(t, "pack slaves ."), " ");
	for(; l != nil; l = tl l)
		if(len hd l > 4 && (hd l)[0:4] == ".Dlg")
			r = hd l :: r;
	return r;
}

# A strip w: msg, a place to type if entry, and buttons, the rightmost
# first; 0, and nothing made, if it needs more than half the window.
strip(t: ref Toplevel, w, ico, msg: string, entry: int, buts: list of (string, string)): int
{
	wid := int cmd(t, ". cget -actwidth");
	ht := int cmd(t, ". cget -actheight");
	if(t.image == nil){
		wid = int cmd(t, ". cget -width");	# not on the screen yet
		ht = int cmd(t, ". cget -height");
	}
	if(wid < 200)
		return 0;
	first: string;
	(nil, sl) := sys->tokenize(tk->cmd(t, "pack slaves ."), " ");
	if(sl != nil)
		first = hd sl;

	cmd(t, "frame " + w + " -relief raised -bd 1");
	cmd(t, "label " + w + ".i");
	font := Font.open(t.display, cmd(t, w + ".i cget -font"));
	room := wid - 40;
	if(entry)
		room -= 100;
	# (a button that kept the keyboard would take it with it)
	for(n := 0; buts != nil; buts = tl buts){
		(lab, act) := hd buts;
		b := w + ".b" + string n++;
		cmd(t, "button " + b + " -takefocus 0 -text " + tk->quote(lab) + " -command {" + act + "}");
		cmd(t, "pack " + b + " -side right -padx 4 -pady 2");
		if(font != nil)
			room -= font.width(lab) + 30;
	}
	if(font != nil){
		lines: int;
		(msg, lines) = wrap(font, msg, room);
		if(2*(lines*font.height + 10) > ht){
			cmd(t, "destroy " + w);
			return 0;
		}
	}
	setico(t, w + ".i", ico, 20);
	cmd(t, "label " + w + ".m -justify left -anchor w -text " + tk->quote(msg));
	cmd(t, "pack " + w + ".i -side left -padx 4");
	if(entry){
		cmd(t, "entry " + w + ".e -relief sunken -bd 2 -width 60");
		cmd(t, "pack " + w + ".m -side left");
		cmd(t, "pack " + w + ".e -side left -fill x -expand 1 -padx 4");
	}else
		cmd(t, "pack " + w + ".m -side left -fill x -expand 1");
	pack := "pack " + w + " -side bottom -fill x";
	if(first != nil)
		pack += " -before " + first;
	cmd(t, pack);

	# the oldest notices go for it
	used := int cmd(t, w + " cget -actheight");
	old: list of string;
	for(l := strips(t); l != nil; l = tl l)
		if(hd l != w){
			used += int cmd(t, hd l + " cget -actheight");
			old = hd l :: old;
		}
	for(l = nil; old != nil; old = tl old)
		l = hd old :: l;
	for(; l != nil && 2*used > ht; l = tl l){
		used -= int cmd(t, hd l + " cget -actheight");
		cmd(t, "destroy " + hd l);
	}
	cmd(t, "update");
	return 1;
}

# s without blanks and newlines: as it is however it was wrapped
squash(s: string): string
{
	o := "";
	for(i := 0; i < len s; i++)
		if(s[i] != ' ' && s[i] != '\n')
			o[len o] = s[i];
	return o;
}

# s in lines no wider than w, cut at a blank where there is one, and
# how many
wrap(font: ref Font, s: string, w: int): (string, int)
{
	o := "";
	n := 1;
	start := 0;	# of the line, in s
	blank := -1;
	for(i := 0; i < len s; i++){
		if(s[i] == '\n'){
			o += s[start:i+1];
			start = i+1;
			blank = -1;
			n++;
			continue;
		}
		if(i > start && font.width(s[start:i+1]) > w){
			e := i;
			if(blank > start)
				e = blank;
			o += s[start:e] + "\n";
			start = e;
			if(e == blank)
				start++;
			blank = -1;
			n++;
			i = start;
			if(i >= len s)
				break;
		}
		if(s[i] == ' ')
			blank = i;
	}
	return (o + s[start:], n);
}

getstring_config := array[] of {
	"label .lab",
	"entry .ent -relief sunken -bd 2 -width 200",
	"pack .lab .ent -side left",
	"bind .ent <Key-\n> {send f 1}",
	"focus .ent"
};

getstring(ctxt: ref Draw->Context, parent: ref Draw->Image, msg: string): string
{
	where := localgeom(parent);
	(t, wmctl) := tkclient->toplevel(ctxt, where, nil, Tkclient->Popup);
	f := chan of string;
	tk->namechan(t, f, "f");

	tkcmds(t, getstring_config);
	cmd(t, ".lab configure -text '" + msg + ":   ");
	tkclient->onscreen(t, nil);
	tkclient->startinput(t, "kbd" :: "ptr" :: nil);

	e := tk->cmd(t, "variable lasterror");
	if(e != "") {
		sys->print("getstring error: %s\n", e);
		return "";
	}
	cmd(t, "update");

	for(;;)alt{
	c := <-t.ctxt.kbd =>
		tk->keyboard(t, c);
	p := <-t.ctxt.ptr =>
		tk->pointer(t, *p);
	c := <-t.ctxt.ctl or
	c = <-wmctl =>
		if(c == "exit")
			return nil;
		tkclient->wmctl(t, c);
	<-f =>
		return tk->cmd(t, ".ent get");
	}
}
Showtk: con 0;

cmd(top: ref Tk->Toplevel, s: string): string
{
	if (Showtk)
		sys->print("%s\n", s);
	e := tk->cmd(top, s);
	if (e != nil && e[0] == '!')
		sys->fprint(sys->fildes(2), "Dialog: tk error %s on '%s'\n", e, s);
	return e;
}
