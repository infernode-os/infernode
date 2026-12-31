implement Keyring;

#
# keyring - Factotum key manager for Lucifer (Tk version)
#
# A graphical keychain front-end to factotum's /mnt/factotum/ctl
# interface, styled by the brutalist Tk defaults. The app never stores
# keys itself — factotum is the sole key store.
#
# Quick-add templates (via the button 2 menu):
#   Email Account    — creates service=imap + service=smtp keys
#   API Key          — service=<name> key (anthropic, openai, etc.)
#   Login            — generic service/domain/user/password
#   Wallet Key       — service=wallet-<chain>-<name>
#   Advanced         — raw attribute editor
#
# Mouse:
#   Button 1     select key / interact with fields
#   Button 2     menu (add / delete / refresh)
# Keyboard:
#   Tab          cycle focus between fields
#   Enter        save key (in form) / Escape cancel / Ctrl-Q quit
#   Delete       delete selected key (in list mode)
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include "tkclient.m";
	tkclient: Tkclient;

include "string.m";
	str: String;

include "lucitheme.m";
	lucitheme: Lucitheme;
	Theme: import lucitheme;

Keyring: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# ── Key representation ────────────────────────────────────────

KeyEntry: adt {
	proto:   string;
	service: string;
	dom:     string;
	user:    string;
	raw:     string;	# full attribute line from ctl
};

# ── Form modes ────────────────────────────────────────────────

ModeList, ModeEmail, ModeAPI, ModeLogin, ModeWallet, ModeAdvanced: con iota;

# A form field: (entry path, label, secret, prefill)
Field: adt {
	path:    string;
	label:   string;
	secret:  int;
	prefill: string;
};

# ── State ─────────────────────────────────────────────────────

top:    ref Toplevel;
wmctl:  chan of string;
actch:  chan of string;
themech: chan of int;
stderr: ref Sys->FD;

keys:    array of ref KeyEntry;
mode:    int;
fields:  array of ref Field;	# fields of the current form
focusi:  int;			# index of the focused field
accent:  string;		# theme accent as #rrggbbff
dim:     string;		# theme dim colour
bgc:     string;		# theme background
statusbg: string;		# status-strip background
statusfg: string;		# status-strip foreground

CTL: con "/mnt/factotum/ctl";

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	str = load String String->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	stderr = sys->fildes(2);
	if(tkclient == nil){
		sys->fprint(stderr, "keyring: cannot load tkclient: %r\n");
		raise "fail:load tkclient";
	}
	lucitheme = load Lucitheme Lucitheme->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();
	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(stderr, "keyring: no window context\n");
		raise "fail:no context";
	}

	loadtheme();

	(top, wmctl) = tkclient->toplevel(ctxt, "-width 420 -height 500",
		"Keyring", Tkclient->Appl);

	actch = chan[8] of string;
	tk->namechan(top, actch, "act");

	buildbase();
	setmode(ModeList);
	refreshkeys();

	flashstatus(keystore());

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	themech = chan[1] of int;
	spawn themelistener();

	for(;;) alt {
	c := <-wmctl or
	c = <-top.ctxt.ctl or
	# top.wreq carries Tk window requests (menu posts create their
	# window through here); a loop that never drains it leaves every
	# posted menu mapped-and-grabbing but windowless — invisible.
	c = <-top.wreq =>
		tkclient->wmctl(top, c);

	# Tk repaints after what it delivers itself; what this loop
	# changes (a key it handles, a menu item's action) is shown by
	# an update, or not until the pointer next moves
	k := <-top.ctxt.kbd =>
		handlekey(k);
		tk->cmd(top, "update");

	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);

	a := <-actch =>
		handleaction(a);
		tk->cmd(top, "update");

	<-themech =>
		loadtheme();
		# Reconfigure the widgets that carry explicit theme colours, then
		# re-theme the rest: retheme repaints every widget, so it comes last.
		tk->cmd(top, ". configure -background " + bgc);
		tk->cmd(top, ".div configure -background " + accent);
		tk->cmd(top, ".status configure -background " + statusbg + " -foreground " + statusfg);
		# re-create the menus / accents that carry explicit colours
		setmode(mode);
		flashstatus("theme updated");
		tkclient->wmctl(top, "retheme");
	}
}

# ── Base layout: listbox (top), form area, status bar ─────────

buildbase()
{
	cmds := array[] of {
		". configure -background " + bgc,

		# upper: key list with scrollbar
		"frame .top",
		"scrollbar .top.sb -command {.top.lb yview}",
		"listbox .top.lb -yscrollcommand {.top.sb set} -selectmode single",
		"pack .top.sb -side left -fill y",
		"pack .top.lb -side left -fill both -expand 1",

		# divider
		"frame .div -height 1 -background " + accent,

		# form container (rebuilt per mode)
		"frame .form",

		# status strip
		"label .status -anchor w -background " + statusbg + " -foreground " + statusfg,

		"pack .top -side top -fill both -expand 1",
		"pack .div -side top -fill x",
		"pack .form -side top -fill x",
		"pack .status -side bottom -fill x",
		"pack propagate . 0",

		# B1 selects a key (the listbox's own); B2 raises the menu at the
		# pointer.  A B1 binding of {%C} ran the command "C", an error
		# on every click: %C is no substitution of Tk's
		"bind .top.lb <ButtonPress-2> {send act menu %X %Y}",
		"bind . <ButtonPress-2> {send act menu %X %Y}",
	};
	tkcmds(cmds);
	buildmenu();
}

# The button 2 menu (mirrors the old mainmenu).
buildmenu()
{
	tk->cmd(top, "menu .ctx");
	items := array[] of {
		("Add Email Account", "email"),
		("Add API Key",       "api"),
		("Add Login",         "login"),
		("Add Wallet Key",    "wallet"),
		("Add Advanced",      "advanced"),
		("",                  ""),
		("Delete Selected",   "delete"),
		("",                  ""),
		("Refresh",           "refresh"),
	};
	for(i := 0; i < len items; i++){
		(label, tok) := items[i];
		if(label == "")
			tk->cmd(top, ".ctx add separator");
		else
			tk->cmd(top, sys->sprint(".ctx add command -label {%s} -command {send act %s}", label, tok));
	}
}

# Rebuild the form area for a mode.
setmode(m: int)
{
	mode = m;
	focusi = 0;
	# clear the form frame
	tk->cmd(top, "destroy .form");
	tk->cmd(top, "frame .form");
	tk->cmd(top, "pack .form -side top -fill x -after .div");

	fields = modefields(m);

	if(len fields == 0){
		# list mode: offer Delete when a key is selected
		tk->cmd(top, "button .form.del -text {Delete} -command {send act delete}");
		tk->cmd(top, "pack .form.del -side left -padx 12 -pady 8");
		updatehint();
		return;
	}

	# one labelled row per field, the label column as wide as the
	# longest label so the rows line up.  Size it in characters ("Nw"):
	# a pixel width cut the labels off on a 3x display.
	labw := 0;
	for(i := 0; i < len fields; i++)
		if(len fields[i].label > labw)
			labw = len fields[i].label;
	for(i = 0; i < len fields; i++){
		f := fields[i];
		row := sys->sprint(".form.r%d", i);
		tk->cmd(top, "frame " + row);
		tk->cmd(top, sys->sprint("label %s.l -text {%s} -width %dw -anchor w", row, f.label, labw));
		show := "";
		if(f.secret)
			show = " -show *";
		tk->cmd(top, sys->sprint("entry %s.e -width 28%s", row, show));
		if(f.prefill != "")
			tk->cmd(top, sys->sprint("%s.e insert 0 {%s}", row, f.prefill));
		tk->cmd(top, sys->sprint("pack %s.l -side left -padx {12 4}", row));
		tk->cmd(top, sys->sprint("pack %s.e -side left -fill x -expand 1 -padx {0 12}", row));
		tk->cmd(top, "pack " + row + " -side top -fill x -pady 2");
		f.path = row + ".e";
	}
	# Save / Cancel buttons
	tk->cmd(top, "frame .form.btns");
	tk->cmd(top, "button .form.btns.save -text {Save} -command {send act save}");
	tk->cmd(top, "button .form.btns.cancel -text {Cancel} -command {send act cancel}");
	tk->cmd(top, "pack .form.btns.save -side left -padx {12 4} -pady 8");
	tk->cmd(top, "pack .form.btns.cancel -side left -pady 8");
	tk->cmd(top, "pack .form.btns -side top -fill x");

	setfocus(0);
	updatehint();
	tk->cmd(top, "update");
}

modefields(m: int): array of ref Field
{
	case m {
	ModeEmail =>
		return array[] of {
			ref Field("", "Server:",   0, ""),
			ref Field("", "User:",     0, ""),
			ref Field("", "Password:", 1, ""),
		};
	ModeAPI =>
		return array[] of {
			ref Field("", "Service:", 0, "anthropic"),
			ref Field("", "API Key:", 1, ""),
		};
	ModeLogin =>
		return array[] of {
			ref Field("", "Service:",  0, ""),
			ref Field("", "Domain:",   0, ""),
			ref Field("", "User:",     0, ""),
			ref Field("", "Password:", 1, ""),
		};
	ModeWallet =>
		return array[] of {
			ref Field("", "Name:",  0, ""),
			ref Field("", "Chain:", 0, "eth"),
			ref Field("", "Key:",   1, ""),
		};
	ModeAdvanced =>
		return array[] of {
			ref Field("", "Attrs:",  0, ""),
			ref Field("", "Secret:", 1, ""),
		};
	}
	return array[0] of ref Field;
}

setfocus(i: int)
{
	if(i < 0 || i >= len fields)
		return;
	focusi = i;
	tk->cmd(top, "focus " + fields[i].path);
	tk->cmd(top, "update");
}

fieldval(i: int): string
{
	if(i < 0 || i >= len fields)
		return "";
	return tk->cmd(top, fields[i].path + " get");
}

updatehint()
{
	if(mode == ModeList)
		setstatusright("button 2: menu");
	else
		setstatusright("Tab: next field   Enter: save");
}

# ── Actions (button / menu commands) ──────────────────────────

handleaction(a: string)
{
	# the button 2 bind sends "menu <X> <Y>" (screen coords)
	(n, toks) := sys->tokenize(a, " ");
	if(n >= 1 && hd toks == "menu"){
		xy := "20 40";
		if(n >= 3 && (hd tl toks)[0] >= '0' && (hd tl toks)[0] <= '9')
			xy = hd tl toks + " " + hd tl tl toks;
		tk->cmd(top, ".ctx post " + xy);
		return;
	}
	case a {
	"email" =>    setmode(ModeEmail);
	"api" =>      setmode(ModeAPI);
	"login" =>    setmode(ModeLogin);
	"wallet" =>   setmode(ModeWallet);
	"advanced" => setmode(ModeAdvanced);
	"refresh" =>
		refreshkeys();
		flashstatus("refreshed");
	"delete" =>   deleteselected();
	"save" =>     savekey();
	"cancel" =>   setmode(ModeList);
	}
}

# ── Save: build the factotum command(s) per mode ──────────────

savekey()
{
	cmds: list of string;
	case mode {
	ModeEmail =>
		dom := fieldval(0); user := fieldval(1); pass := fieldval(2);
		if(dom == "" || user == "" || pass == ""){ flashstatus("error: fill all fields"); return; }
		cmds =
			sys->sprint("key proto=pass service=imap dom=%q user=%q !password=%q", dom, user, pass) ::
			sys->sprint("key proto=pass service=smtp dom=%q user=%q !password=%q", dom, user, pass) :: nil;
	ModeAPI =>
		svc := fieldval(0); pass := fieldval(1);
		if(svc == "" || pass == ""){ flashstatus("error: fill all fields"); return; }
		cmds = sys->sprint("key proto=pass service=%q user=apikey !password=%q", svc, pass) :: nil;
	ModeLogin =>
		svc := fieldval(0); dom := fieldval(1); user := fieldval(2); pass := fieldval(3);
		if(svc == "" || user == "" || pass == ""){ flashstatus("error: fill service, user, and password"); return; }
		a := sys->sprint("key proto=pass service=%q", svc);
		if(dom != "")
			a += sys->sprint(" dom=%q", dom);
		a += sys->sprint(" user=%q !password=%q", user, pass);
		cmds = a :: nil;
	ModeWallet =>
		wname := fieldval(0); chain := fieldval(1); wkey := fieldval(2);
		if(wname == "" || chain == "" || wkey == ""){ flashstatus("error: fill all fields"); return; }
		svc := "wallet-" + chain + "-" + wname;
		cmds = sys->sprint("key proto=pass service=%q user=key !password=%q", svc, wkey) :: nil;
	ModeAdvanced =>
		raw := fieldval(0); pass := fieldval(1);
		if(raw == ""){ flashstatus("error: enter attributes"); return; }
		if(!strcontains(raw, "proto="))
			raw = "proto=pass " + raw;
		a := "key " + raw;
		if(pass != "")
			a += sys->sprint(" !password=%q", pass);
		cmds = a :: nil;
	* =>
		return;
	}

	for(l := cmds; l != nil; l = tl l)
		if(writectl(hd l) < 0)
			return;
	done := "key added";
	if(mode == ModeEmail)
		done = "added email keys";
	setmode(ModeList);
	refreshkeys();
	save(done);
}

deleteselected()
{
	sel := tk->cmd(top, ".top.lb curselection");
	if(sel == nil || sel == ""){ flashstatus("no key selected"); return; }
	i := int sel;
	if(i < 0 || i >= len keys){ flashstatus("no key selected"); return; }
	# delkey deletes every key that has the attributes given, so one
	# whose attributes another has too cannot be deleted alone
	for(j := 0; j < len keys; j++)
		if(j != i && hasall(keys[j].raw, keys[i].raw)){
			flashstatus("not deleted: this one would go too: " + keylabel(keys[j]));
			return;
		}
	if(writectl("delkey " + keys[i].raw) < 0)
		return;
	refreshkeys();
	save("key deleted");
}

# Has key k every attribute of key a, as factotum matches them (it
# looks at neither role nor disabled)?
hasall(k, a: string): int
{
	kl := str->unquoted(k);
	for(al := str->unquoted(a); al != nil; al = tl al){
		(name, nil) := splitkv(hd al);
		if(name == "role" || name == "disabled")
			continue;
		for(l := kl; l != nil; l = tl l)
			if(hd l == hd al)
				break;
		if(l == nil)
			return 0;
	}
	return 1;
}

# Have factotum save its keys, and say what was done and whether it
# was saved
save(done: string)
{
	if(writectl("sync") < 0)
		done += ", not saved: " + ctlerr;
	flashstatus(done);
}

# ── factotum I/O ──────────────────────────────────────────────

ctlerr: string;	# why the last writectl failed

writectl(cmd: string): int
{
	fd := sys->open(CTL, Sys->OWRITE);
	if(fd == nil){
		ctlerr = sys->sprint("%r");
		m := "error: " + ctlerr;
		flashstatus(m);
		sys->fprint(stderr, "keyring: %s\n", m);
		return -1;
	}
	b := array of byte cmd;
	if(sys->write(fd, b, len b) < 0){
		ctlerr = sys->sprint("%r");
		m := "error: " + ctlerr;
		flashstatus(m);
		sys->fprint(stderr, "keyring: %s\n", m);
		return -1;
	}
	return 0;
}

refreshkeys()
{
	fd := sys->open(CTL, Sys->OREAD);
	if(fd == nil){
		flashstatus("factotum not available");
		keys = array[0] of ref KeyEntry;
		repopulate();
		return;
	}
	all := "";
	buf := array[8192] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	for(;;){
		n := sys->read(fd, buf[cut:], len buf - cut);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, cut + n);
		all += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	kl: list of ref KeyEntry;
	(nil, lines) := sys->tokenize(all, "\n");
	for(; lines != nil; lines = tl lines){
		line := hd lines;
		if(len line > 4 && line[0:4] == "key ")
			line = line[4:];
		if(line == "")
			continue;
		kl = parsekey(line) :: kl;
	}
	# preserve file order
	n := len kl;
	keys = array[n] of ref KeyEntry;
	for(i := n - 1; i >= 0; i--){
		keys[i] = hd kl;
		kl = tl kl;
	}
	repopulate();
	setstatusleft(sys->sprint("%d key%s", n, plural(n)));
}

parsekey(line: string): ref KeyEntry
{
	ke := ref KeyEntry("", "", "", "", line);
	for(toks := str->unquoted(line); toks != nil; toks = tl toks){
		t := hd toks;
		(name, val) := splitkv(t);
		case name {
		"proto" =>   ke.proto = val;
		"service" => ke.service = val;
		"dom" =>     ke.dom = val;
		"user" =>    ke.user = val;
		}
	}
	return ke;
}

splitkv(t: string): (string, string)
{
	for(i := 0; i < len t; i++)
		if(t[i] == '=')
			return (t[0:i], t[i+1:]);
	return (t, "");
}

repopulate()
{
	tk->cmd(top, ".top.lb delete 0 end");
	if(len keys == 0){
		tk->cmd(top, ".top.lb insert end {(no keys — button 2 to add)}");
		return;
	}
	for(i := 0; i < len keys; i++)
		tk->cmd(top, ".top.lb insert end " + tk->quote(keylabel(keys[i])));
}

keylabel(ke: ref KeyEntry): string
{
	s := "?";
	if(ke.proto != "")
		s = ke.proto;
	if(ke.service != "")
		s += "  " + ke.service;
	if(ke.dom != "")
		s += "  " + ke.dom;
	if(ke.user != "")
		s += "  user=" + ke.user;
	return s;
}

# Where a key added now is kept, from the one program that knows:
# factotum's secstore file (factotum(4)).  It was whether a file in
# /tmp existed, which anything could make and which stayed from boot
# to boot: "Keys persist to secstore" over keys that were in memory
# only.
keystore(): string
{
	fd := sys->open("/mnt/factotum/secstore", Sys->OREAD);
	if(fd == nil)
		return "Keys are in-memory only (factotum does not say where they are kept)";
	buf := array[512] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "Keys are in-memory only (factotum does not say where they are kept)";
	s := string buf[0:n];
	while(len s > 0 && s[len s-1] == '\n')
		s = s[0:len s-1];
	(nil, f) := sys->tokenize(s, " ");
	if(f == nil)
		return "Keys are in-memory only";
	case hd f {
	"saving" =>
		return "Keys persist to secstore";
	"notsaving" =>
		why := "";
		if(len s > len "notsaving ")
			why = ": " + s[len "notsaving ":];
		return "Keys are NOT being saved" + why;
	}
	return "Keys are in-memory only (login was skipped)";
}

# ── Keyboard ──────────────────────────────────────────────────

handlekey(k: int)
{
	# Delete: DEL as SDL sends it, or keyboard.h's (16rFF9F, an X11
	# keysym, was never sent: Delete did nothing)
	Kdel: con 16rE064;	# Keyboard->Del
	DEL: con 16r7F;
	# Ctrl-Q quits
	if(k == 'q' - 16r60){
		tkclient->wmctl(top, "exit");
	}
	# Escape cancels the form / clears selection
	if(k == 27){
		if(mode != ModeList)
			setmode(ModeList);
		else
			tk->cmd(top, ".top.lb selection clear 0 end");
		return;
	}
	# Tab cycles focus through the form fields
	if(k == '\t'){
		if(len fields > 0)
			setfocus((focusi + 1) % len fields);
		return;
	}
	# Enter saves when editing a form
	if((k == '\n' || k == '\r') && mode != ModeList){
		savekey();
		return;
	}
	# Delete removes the selected key in list mode
	if((k == Kdel || k == DEL) && mode == ModeList){
		deleteselected();
		return;
	}
	# everything else goes to the focused Tk widget
	tk->keyboard(top, k);
}

# ── Status bar ────────────────────────────────────────────────

statusleft  := "";
statusright := "";

setstatusleft(s: string)  { statusleft = s; drawstatus(); }
setstatusright(s: string) { statusright = s; drawstatus(); }
flashstatus(s: string)    { statusleft = s; drawstatus(); }

drawstatus()
{
	t := statusleft;
	if(statusright != "")
		t += "    —    " + statusright;
	tk->cmd(top, ".status configure -text " + tk->quote(t));
}

# ── Theme ─────────────────────────────────────────────────────

loadtheme()
{
	th: ref Theme;
	if(lucitheme != nil)
		th = lucitheme->gettheme();
	if(th == nil)
		th = ref Theme;
	accent = col(th.accent >> 8);
	dim = col(th.dim >> 8);
	bgc = col(th.bg >> 8);
	statusbg = col(th.editstatus >> 8);
	statusfg = col(th.editstattext >> 8);
}

col(v: int): string
{
	return sys->sprint("#%06xff", v & 16rFFFFFF);
}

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

# ── Helpers ───────────────────────────────────────────────────

plural(n: int): string
{
	if(n == 1)
		return "";
	return "s";
}

strcontains(s, sub: string): int
{
	ls := len s; lsub := len sub;
	if(lsub > ls)
		return 0;
	for(i := 0; i <= ls - lsub; i++)
		if(s[i:i+lsub] == sub)
			return 1;
	return 0;
}

tkcmds(cmds: array of string)
{
	for(i := 0; i < len cmds; i++){
		e := tk->cmd(top, cmds[i]);
		if(e != nil && len e > 0 && e[0] == '!')
			sys->fprint(stderr, "keyring: tk error %s on %s\n", e, cmds[i]);
	}
}
