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

	# the strips there: .Dlg0, .Dlg1, ... the latest nearest the edge
	(nil, l) := sys->tokenize(tk->cmd(t, "pack slaves ."), " ");
	first: string;
	strips: list of string;		# oldest first
	next := 0;
	if(l != nil)
		first = hd l;
	for(; l != nil; l = tl l){
		w := hd l;
		if(len w < 5 || w[0:4] != ".Dlg")
			continue;
		if(squash(tk->cmd(t, w + ".m cget -text")) == squash(msg))
			return;
		if(next == 0)
			next = int w[4:] + 1;
		strips = w :: strips;
	}

	wid := int cmd(t, ". cget -actwidth");
	ht := int cmd(t, ". cget -actheight");
	if(t.image == nil){
		wid = int cmd(t, ". cget -width");	# not on the screen yet
		ht = int cmd(t, ". cget -height");
	}
	w := ".Dlg" + string next;
	cmd(t, "frame " + w + " -relief raised -bd 1");
	cmd(t, "button " + w + ".b -text Dismiss -takefocus 0 -command {destroy " + w + "; update}");
	font := Font.open(t.display, cmd(t, w + ".b cget -font"));
	lines := 1;
	text := msg;
	if(font != nil){
		(text, lines) = wrap(font, msg, wid - font.width("Dismiss") - 70);
		if(wid < 200 || 2*(lines*font.height + 10) > ht){
			cmd(t, "destroy " + w);
			spawn box(ctxt, t.image, ico, title, msg);
			return;
		}
	}
	cmd(t, "label " + w + ".i");
	setico(t, w + ".i", ico, 20);
	cmd(t, "label " + w + ".m -justify left -anchor w -text " + tk->quote(text));
	cmd(t, "pack " + w + ".b -side right -padx 4 -pady 2");
	cmd(t, "pack " + w + ".i -side left -padx 4");
	cmd(t, "pack " + w + ".m -side left -fill x -expand 1");
	pack := "pack " + w + " -side bottom -fill x";
	if(first != nil)
		pack += " -before " + first;
	cmd(t, pack);
	used := int cmd(t, w + " cget -actheight");
	for(l = strips; l != nil; l = tl l)
		used += int cmd(t, hd l + " cget -actheight");
	for(; strips != nil && 2*used > ht; strips = tl strips){
		used -= int cmd(t, hd strips + " cget -actheight");
		cmd(t, "destroy " + hd strips);
	}
	cmd(t, "update");
}

box(ctxt: ref Draw->Context, parent: ref Draw->Image, ico, title, msg: string)
{
	prompt(ctxt, parent, ico, title, msg, 0, "Dismiss" :: nil);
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
