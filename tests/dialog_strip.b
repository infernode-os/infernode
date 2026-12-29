implement DialogStrip;

#
# dialog(2)'s notice in a window of its own, for
# tests/host/wm_dialog_test.sh, run under wm/wm: what the window looks
# like after each step is printed after N, for the script to check.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include "tkclient.m";
	tkclient: Tkclient;

include "dialog.m";
	dialog: Dialog;

DialogStrip: module
{
	init:	fn(ctxt: ref Draw->Context, args: list of string);
};

t: ref Toplevel;
ctxt: ref Draw->Context;

init(c: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	dialog = load Dialog Dialog->PATH;
	tkclient->init();
	dialog->init();
	ctxt = c;
	wmctl: chan of string;
	(t, wmctl) = tkclient->toplevel(ctxt, "-width 400 -height 300", "strip", Tkclient->Appl);
	tk->cmd(t, "text .body; pack .body -fill both -expand 1; focus .body; update");
	tkclient->onscreen(t, nil);
	tkclient->startinput(t, "kbd" :: "ptr" :: nil);
	spawn steps();
	for(;;) alt {
	k := <-t.ctxt.kbd =>
		tk->keyboard(t, k);
	p := <-t.ctxt.ptr =>
		tk->pointer(t, *p);
	s := <-t.ctxt.ctl or
	s = <-t.wreq or
	s = <-wmctl =>
		tkclient->wmctl(t, s);
	}
}

say(name: string)
{
	sys->sleep(500);
	(nil, l) := sys->tokenize(tk->cmd(t, "pack slaves ."), " ");
	n := 0;
	low := int tk->cmd(t, ". cget -actheight");
	lines := 0;
	for(; l != nil; l = tl l)
		if(len hd l > 3 && ((hd l)[0:4] == ".Dlg" || hd l == ".Ask")){
			n++;
			(nl, nil) := sys->tokenize(tk->cmd(t, hd l + ".m cget -text"), "\n");
			lines += nl;
			b := hd l + ".b0 cget ";
			if(int tk->cmd(t, b + "-actx") + int tk->cmd(t, b + "-actwidth") > t.image.r.max.x)
				sys->print("N %s Dismiss is past the window's edge\n", name);
		}
	# strips, lines of text in them, the body's height, the focus and
	# what the body holds
	sys->print("N %s strips=%d lines=%d of=%d body=%d focus=%s text=%s\n", name, n, lines, low,
		int tk->cmd(t, ".body cget -actheight"), tk->cmd(t, "focus"), tk->cmd(t, ".body get 1.0 end"));
}

typein(s: string)
{
	fd := sys->open("/dev/keyboard", Sys->OWRITE);
	sys->fprint(fd, "%s", s);
}

notice(title, msg: string)
{
	dialog->notice(ctxt, t, "error -fg red", title, msg);
}

dismiss()
{
	(nil, l) := sys->tokenize(tk->cmd(t, "pack slaves ."), " ");
	for(; l != nil; l = tl l)
		if(len hd l > 4 && (hd l)[0:4] == ".Dlg")
			tk->cmd(t, hd l + ".b0 invoke");
}

reply(name: string, c: chan of string)
{
	timer := chan[1] of int;
	spawn after(timer);
	alt {
	a := <-c =>
		(b, s) := dialog->answer(t, a);
		sys->print("N reply-%s %d [%s]\n", name, b, s);
	<-timer =>
		sys->print("N reply-%s none\n", name);
	}
}

after(c: chan of int)
{
	sys->sleep(5000);
	c <-= 1;
}

steps()
{
	sys->sleep(1000);
	say("none");
	notice("Save", "disk full {[$x \\");
	say("one");
	typein("typed");
	say("typed");
	notice("Save", "disk full {[$x \\");
	say("same");
	notice("Load", "can't open /a/path/long/enough/that/it/does/not/fit/on/one/line/of/a/window/four/hundred/wide: file does not exist");
	say("long");
	dismiss();
	sys->print("N errors %s\n", tk->cmd(t, "variable lasterror"));
	say("dismissed");
	for(i := 0; i < 5; i++)
		notice("Number", string i);
	say("five");
	sys->print("N latest %s\n", tk->cmd(t, ".Dlg4.m cget -text"));
	dismiss();
	notice("Sized", "a window made another size with this shown");
	tkclient->wmctl(t, "!reshape . -1 0 0 600 500");
	say("resized");
	dismiss();
	tkclient->wmctl(t, "!reshape . -1 0 0 180 60");
	sys->sleep(500);
	notice("Small", "a window with no room");
	say("small");
	b := array[1024] of byte;
	n := sys->read(sys->open("/chan/wmwindows", Sys->OREAD), b, len b);
	(nw, nil) := sys->tokenize(string b[0:n], "\n");
	sys->print("N windows %d\n", nw);
	typein("\n");		# the box's, which has the keyboard
	sys->print("N errors %s\n", tk->cmd(t, "variable lasterror"));
	say("still");
	tkclient->wmctl(t, "!reshape . -1 0 0 500 300");
	sys->sleep(500);
	c := dialog->ask(ctxt, t, "question", "Go on?", 0, "Yes" :: "No" :: nil);
	tk->cmd(t, "focus .body");
	typein("?");
	say("asked");
	c = dialog->ask(ctxt, t, nil, "Name", 1, "OK" :: "Cancel" :: nil);
	say("entry");
	typein("a b; destroy .body [x} \\n");
	sys->sleep(300);
	typein("\n");
	reply("typed", c);
	c = dialog->ask(ctxt, t, nil, "Name", 1, "OK" :: "Cancel" :: nil);
	typein("x");
	sys->sleep(300);
	typein("\u001b");
	reply("escape", c);
	say("answered");
	sys->print("N errors %s\n", tk->cmd(t, "variable lasterror"));
	tkclient->wmctl(t, "!reshape . -1 0 0 180 60");
	sys->sleep(500);
	c = dialog->ask(ctxt, t, nil, "Name", 1, "OK" :: "Cancel" :: nil);
	sys->sleep(1000);
	typein("in a box\n");
	reply("box", c);
	sys->print("N done\n");
	sys->fprint(sys->open("#c/sysctl", Sys->OWRITE), "halt");
}
