implement Needkey;

#
# wm/needkey -a server reply — the question auth/needkeyui asks the user
# for factotum(4): whether to allow server, a TLS server that does not
# speak CNSA's TLS (tls(2)).  Allow or Deny writes "allow" or "deny" to
# the file reply and the window goes; closing it is Deny.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "tk.m";
	tk: Tk;

include "tkclient.m";
	tkclient: Tkclient;

include "lucitheme.m";
	lucitheme: Lucitheme;
	Theme: import lucitheme;

Needkey: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	args = tl args;
	if(len args != 3 || hd args != "-a"){
		sys->fprint(stderr, "usage: wm/needkey -a server reply\n");
		raise "fail:usage";
	}
	server := hd tl args;
	reply := hd tl tl args;
	answer := "deny";
	{
		answer = window(ctxt, server);
	} exception e {
	"*" =>
		sys->fprint(stderr, "needkey: %s\n", e);
	}
	fd := sys->create(reply, Sys->OWRITE, 8r600);
	if(fd == nil || sys->fprint(fd, "%s\n", answer) < 0)
		sys->fprint(stderr, "needkey: %s: %r\n", reply);
}

window(ctxt: ref Draw->Context, server: string): string
{
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	if(tk == nil || tkclient == nil)
		raise sys->sprint("fail:cannot load Tk: %r");
	lucitheme = load Lucitheme Lucitheme->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();
	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if(ctxt == nil)
		raise "fail:no window context";

	(bg, fg, accent) := colours();

	(top, wmctl) := tkclient->toplevel(ctxt, "-width 440 -height 240", "Allow a connection?", Tkclient->Appl);
	act := chan[1] of string;
	tk->namechan(top, act, "act");
	text := "Allow connections to " + server + "?\n\n" +
		"It does not speak CNSA's TLS, the post-quantum suite this machine " +
		"requires. Allowed, any program here may reach it with ordinary TLS, " +
		"from its next connection. Factotum keeps the answer: " +
		"delkey proto=cnsaexempt server=" + server + " takes it back.";
	cmds := array[] of {
		". configure -background " + bg,
		"frame .f -background " + bg,
		"label .f.h -text {Allow a connection?} -anchor w -background " + bg + " -foreground " + accent,
		"text .f.t -wrap word -width 400 -height 130 -borderwidth 0 -highlightthickness 0 -background " + bg + " -foreground " + fg,
		"frame .f.b -background " + bg,
		"button .f.b.allow -text Allow -command {send act allow}",
		"button .f.b.deny -text Deny -command {send act deny}",
		"pack .f.b.deny .f.b.allow -side right -padx 6",
		"pack .f.h -anchor w -padx 10 -pady 8",
		"pack .f.t -fill both -expand 1 -padx 10",
		"pack .f.b -anchor e -fill x -padx 10 -pady 10",
		"pack .f -fill both -expand 1",
	};
	for(i := 0; i < len cmds; i++)
		tk->cmd(top, cmds[i]);
	tk->cmd(top, ".f.t insert end " + tk->quote(text));
	tk->cmd(top, ".f.t configure -state disabled");
	tk->cmd(top, "update");
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);
	themech := chan[1] of int;
	if(lucitheme != nil)
		spawn themelistener(themech);
	for(;;) alt {
	<-themech =>
		(bg, fg, accent) = colours();
		tk->cmd(top, ". configure -background " + bg);
		tk->cmd(top, ".f configure -background " + bg);
		tk->cmd(top, ".f.b configure -background " + bg);
		tk->cmd(top, ".f.h configure -background " + bg + " -foreground " + accent);
		tk->cmd(top, ".f.t configure -background " + bg + " -foreground " + fg);
		tkclient->wmctl(top, "retheme");
	c := <-wmctl or
	c = <-top.ctxt.ctl or
	c = <-top.wreq =>
		if(c == "exit")
			return "deny";
		tkclient->wmctl(top, c);
	k := <-top.ctxt.kbd =>
		tk->keyboard(top, k);
	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);
	a := <-act =>
		return a;
	}
}

colours(): (string, string, string)
{
	th: ref Theme;
	if(lucitheme != nil)
		th = lucitheme->gettheme();
	if(th == nil)
		th = ref Theme;
	return (col(th.bg >> 8), col(th.text >> 8), col(th.accent >> 8));
}

themelistener(c: chan of int)
{
	w := lucitheme->watch();
	for(;;){
		<-w;
		alt {
		c <-= 1 =>
			;
		* =>
			;
		}
	}
}

col(v: int): string
{
	return sys->sprint("#%06xff", v & 16rFFFFFF);
}
