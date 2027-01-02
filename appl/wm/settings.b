implement Settings;

#
# settings - System preferences for Lucifer
#
# A graphical settings app that provides a non-technical interface
# for configuring: the LLM service, active tools, tool budget,
# namespace paths, agent prompts, startup profile, messaging,
# security, auditing, snapshots, web pages, and theme.
#
# Configuration reads/writes:
#   Tool budget:  /tool/budget + /tool/ctl budget-add/budget-remove (live, ephemeral)
#   Active tools: /tool/tools + /tool/ctl add/remove (live, ephemeral)
#   Paths:        /tool/paths + /tool/ctl bindpath/unbindpath (live, ephemeral)
#   Prompts:      /lib/veltro/meta.txt, /lib/veltro/agents/task.txt (persistent)
#   Profile:      /lib/sh/profile (persistent, restart required)
#   Theme:        /lib/lucifer/theme/current (persistent, live: lucitheme)
#
# Settings marked "restart required" flash a warning in the status bar.
#
# Mouse:
#   Button 1     select / toggle / interact
#   Button 3     context menu (future)
#
# Keyboard:
#   Tab          cycle focus between fields
#   Enter        confirm / apply
#   Escape       cancel edits
#   Ctrl-Q       quit
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include "tkclient.m";
	tkclient: Tkclient;

include "keyringinst.m";
	keyringinst: Keyringinst;

include "bioauth.m";
	bioauth: Bioauth;

include "dial.m";	# secstore.m names Dial->Connection
include "secstore.m";	# twofaslot.m names Secstore->Creds
include "twofaslot.m";

include "developers.m";
	twofaslot: Twofaslot;

include "twofa.m";
	twofa: Twofa;

include "keyring.m";

include "security.m";
	random: Random;

include "string.m";
	str: String;

include "env.m";

include "dialnorm.m";
	dialnorm: Dialnorm;

include "lucitheme.m";

include "plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;

Settings: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# for running one-shot commands (snapd -1) in-process
Runnable: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# ── Categories ─────────────────────────────────────────────────

# What the system does first, how it looks last.
CatLLM, CatTools, CatBudget, CatPaths, CatPrompts, CatProfile, CatMessaging, CatSecurity, CatAudit, CatSnapshots, CatWeb, CatSpeech, CatTheme, CatNetwork, CatDisks, CatUpdates, CatDevelopers: con iota;
NCATS: con 17;

catnames := array[] of {
	"LLM Service",
	"Initial Active Tools",
	"Delegatable Tools",
	"Namespace Paths",
	"Agent Prompts",
	"Startup Profile",
	"Messaging",
	"Security",
	"Auditing",
	"Snapshots",
	"Web Pages",
	"Speech",
	"Theme",
	"Network",
	"Disks",
	"Updates",
	"Trusted Developers",
};

# Short aliases for -c <name>: tab-friendly identifiers a launcher can
# pass to open Settings directly on a given panel. Index parallels
# the categories above. See INFR-100.
catshortnames := array[] of {
	"llm",
	"tools",
	"delegated",
	"paths",
	"prompts",
	"profile",
	"messaging",
	"security",
	"audit",
	"snapshots",
	"web",
	"speech",
	"theme",
	"network",
	"disks",
	"updates",
	"developers",
};

# ── State ──────────────────────────────────────────────────────

# Tk host
top: ref Toplevel;
wmctl: chan of string;
actch: chan of string;
display_g: ref Display;
ctxt_g: ref Draw->Context;	# for an editor window of our own (openineditor)
category: int;		# current category index
mobile := 0;		# /env/infmobile=1 (kept for parity; Tk sizes itself)
TAPMIN: con 132;

# Theme colours resolved to #rrggbbff strings for Tk
c_bg:	string;
c_fg:	string;
c_dim:	string;
c_accent: string;
c_border: string;
c_selbg: string;	# the theme's selection, and its text
c_seltext: string;

SFONT: con "/fonts/combined/go.14.font";

# Panel data (names/labels — the dispatch tables, kept verbatim)
theme_names: array of string;
llm_mode_names := array[] of { "local", "remote" };
llm_mode_labels := array[] of { "Local", "Remote (9P)" };
# "cli" and "codex" are the host-side CLI gateways (claude-gate,
# tools/claude-gate/; codex-gate, tools/codex-gate/): Anthropic models over
# the host's Claude Code CLI login, or OpenAI models over its ChatGPT Codex
# CLI login (subscription billing) instead of an API key. On the wire both
# are OpenAI-shaped on localhost, so llmsrv dials them with -b openai; the
# distinct ndb values keep the intent visible to this UI and the boot
# profile.
llm_backend_names := array[] of { "api", "openai", "cli", "codex" };
llm_backend_labels := array[] of { "Remote API", "Local model", "Claude CLI", "Codex CLI" };
llm_stack_names  := array[] of { "ollama", "sglang", "custom" };
llm_stack_labels := array[] of { "Ollama (:11434)", "SGLang (:30000)", "Custom URL" };
llm_is_remote: int;		# reflects the mode radio
llm_mode_set: int;		# 1 once llm_is_remote was seeded from config/click —
				# without this the first panel build showed the
				# local fields even when /lib/ndb/llm said remote
llm_backend_sel := "";		# backend radio click, preserved across the panel
				# rebuild (which re-reads /lib/ndb/llm and would
				# otherwise snap the radio back to the old value)
llm_have_synthfs: int;		# 1 when /llm/ctl is mountable
llm_models: array of string;	# current model catalogue (for tap-to-fill)

tool_names:   array of string;
budget_names:  array of string;
path_items:   array of string;	# current /tool/paths listing
prompt_files := array[] of {
	("/lib/veltro/meta.txt", "Meta Agent Prompt"),
	("/lib/veltro/agents/task.txt", "Task Agent Prompt"),
};

stderr: ref Sys->FD;
themech: chan of int;
netch: chan of string;	# the Network panel's workers: scans, joins, pairing

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	str = load String String->PATH;
	if(tk == nil || tkclient == nil){
		sys->fprint(sys->fildes(2), "settings: cannot load Tk: %r\n");
		raise "fail:cannot load Tk";
	}
	dialnorm = load Dialnorm Dialnorm->PATH;
	keyringinst = load Keyringinst Keyringinst->PATH;
	if(keyringinst != nil)
		keyringinst->init();

	bioauth = load Bioauth Bioauth->PATH;
	if(bioauth != nil)
		bioauth->init();
	twofaslot = load Twofaslot Twofaslot->PATH;
	if(twofaslot != nil)
		twofaslot->init();
	twofa = load Twofa Twofa->PATH;
	if(twofa != nil) {
		twofa->init();
		twofa->mount();
	}
	random = load Random Random->PATH;
	stderr = sys->fildes(2);

	if(ctxt == nil) {
		sys->fprint(stderr, "settings: no window context\n");
		raise "fail:no context";
	}

	# KLUDGE-MOBILE-ACCORDION-INFR-119 — same env var lucifer.b reads;
	# floors interactive row heights at a 44pt finger tap target.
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
	# A phone has no host to run a CLI gateway, or the CLI it serves
	# (iOS cannot run one at all): the backends are the first two.  A
	# phone uses a computer's CLI login through Remote (9P).
	if(mobile){
		llm_backend_names = llm_backend_names[0:2];
		llm_backend_labels = llm_backend_labels[0:2];
	}

	# Parse -c <name> to choose initial category. Quietly ignore unknown
	# flags / arguments — launchers should not crash settings if a future
	# build of lucibridge passes options this version doesn't understand.
	startcat := CatLLM;
	asked := 0;
	if(argv != nil)
		argv = tl argv;	# drop progname
	while(argv != nil) {
		a := hd argv;
		argv = tl argv;
		if(a == "-c" && argv != nil) {
			asked = 1;
			name := hd argv;
			argv = tl argv;
			for(i := 0; i < len catshortnames; i++) {
				if(catshortnames[i] == name) {
					startcat = i;
					break;
				}
			}
		}
	}

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	(top, wmctl) = tkclient->toplevel(ctxt, "-width 560 -height 440", "Settings", Tkclient->Appl);
	display_g = top.display;
	ctxt_g = ctxt;

	loadcolors();

	actch = chan[16] of string;
	tk->namechan(top, actch, "act");
	netch = chan[8] of string;
	speechch = chan[8] of string;
	dskch = chan[8] of string;
	snpch = chan[8] of string;
	updch = chan[8] of (int, string, string);

	category = startcat;
	listfirst = mobile && !asked;
	buildui();

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);
	if(mobile && !listfirst)
		buildpanel(category);	# now that its width is known

	# Listen for live theme changes from /mnt/ui/event
	themech = chan[1] of int;
	spawn themelistener();

	# Main event loop
	for(;;) {
		alt {
		c := <-wmctl or
		c = <-top.ctxt.ctl or
		# top.wreq carries Tk window requests (menu posts create their
		# window through here); a loop that never drains it leaves every
		# posted menu mapped-and-grabbing but windowless — invisible.
		c = <-top.wreq =>
			tkclient->wmctl(top, c);
		k := <-top.ctxt.kbd =>
			tk->keyboard(top, k);
		ptr := <-top.ctxt.ptr =>
			if(!mobile || !dragscroll(ptr))
				tk->pointer(top, *ptr);
		# what this loop changes (a menu or button's action, a
		# worker's result) is shown by an update; Tk repaints only
		# after what it delivers itself
		a := <-actch =>
			handleaction(a);
			tk->cmd(top, "update");
		r := <-netch =>
			netresult(r);
			tk->cmd(top, "update");
		r := <-speechch =>
			speechresult(r);
			tk->cmd(top, "update");
		r := <-dskch =>
			dskresult(r);
			tk->cmd(top, "update");
		r := <-snpch =>
			snpresult(r);
			tk->cmd(top, "update");
		(gen, what, said) := <-updch =>
			updresult(gen, what, said);
			tk->cmd(top, "update");
		<-themech =>
			reloadcolors();
		}
	}
}

# ── Tk UI ──────────────────────────────────────────────────────

tkcmds(cmds: array of string)
{
	for(i := 0; i < len cmds; i++){
		e := tk->cmd(top, cmds[i]);
		if(e != nil && len e > 0 && e[0] == '!')
			sys->fprint(stderr, "settings: tk error %s on %s\n", e, cmds[i]);
	}
}

# Read a Tk -variable (radio/check state).
tkv(name: string): string
{
	return tk->cmd(top, "variable " + name);
}

# Read an entry's contents.
eget(path: string): string
{
	return tk->cmd(top, path + " get");
}

buildui()
{
	# Width in characters: a listbox's default width is pixels, which on a
	# 3x display leaves the category names cut off after a few letters.
	catw := 0;
	for(i := 0; i < len catnames; i++)
		if(len catnames[i] > catw)
			catw = len catnames[i];
	tkcmds(array[] of {
		". configure -background " + c_bg,
		"frame .cats -background " + c_bg,
		"listbox .cats.lb -font " + SFONT + " -selectmode browse -width " + string catw + "w" +
			" -background " + c_bg + " -foreground " + c_fg +
			" -selectbackground " + c_selbg + " -selectforeground " + c_seltext,
		"pack .cats.lb -side top -fill both -expand 1",
		"label .status -anchor w -background " + c_bg + " -foreground " + c_dim,
		"pack .status -side bottom -fill x",
		"pack propagate . 0",
		"bind .cats.lb <ButtonRelease-1> {send act cat}",
	});
	for(i = 0; i < len catnames; i++)
		tk->cmd(top, sys->sprint(".cats.lb insert end {%s}", catnames[i]));
	tk->cmd(top, sys->sprint(".cats.lb selection set %d", category));
	if(mobile){
		# A phone is too narrow for the list beside a panel: the list,
		# then the panel chosen with a way back, scrolled when it is
		# longer than the screen.
		tkcmds(array[] of {
			"button .back -text {< All settings} -command {send act back}",
			"scrollbar .sb -command {.cv yview}",
			"canvas .cv -background " + c_bg + " -borderwidth 0 -yscrollcommand {.sb set}",
		});
		if(listfirst){
			showlist();
			tk->cmd(top, "update");
			return;
		}
	}else
		tkcmds(array[] of {
			"pack .cats -side left -fill y",
			"frame .content -background " + c_bg,
			"pack .content -side left -fill both -expand 1",
		});
	buildpanel(category);
	tk->cmd(top, "update");
}

# a phone's list of categories, alone
showlist()
{
	listfirst = 1;
	tk->cmd(top, ".cv delete all");
	tk->cmd(top, "destroy .content");
	tk->cmd(top, "pack forget .back .sb .cv");
	tk->cmd(top, "pack .cats -side top -fill both -expand 1");
	tk->cmd(top, "update");
}

# Rebuild the content pane for the current category: beside the list,
# or on a phone in its place.
buildpanel(cat: int)
{
	fresh := cat != category || listfirst;
	category = cat;
	if(mobile){
		listfirst = 0;
		tk->cmd(top, ".cv delete all");
		tk->cmd(top, "destroy .content");
		tk->cmd(top, "pack forget .cats");
		tk->cmd(top, "pack .back -side top -anchor w -padx 4 -pady 4");
		tk->cmd(top, "pack .sb -side right -fill y");
		tk->cmd(top, "pack .cv -side left -fill both -expand 1");
		tk->cmd(top, "update");
		wrappx = int tk->cmd(top, ".cv cget -actwidth") - 24;	# 0 before the window is up
		if(wrapfont == nil)
			wrapfont = Font.open(display_g, tk->cmd(top, ".back cget -font"));
		tk->cmd(top, "frame .content -background " + c_bg);
		tk->cmd(top, ".cv create window 4 0 -window .content -anchor nw");
	}else{
		tk->cmd(top, "destroy .content");
		tk->cmd(top, "frame .content -background " + c_bg);
		tk->cmd(top, "pack .content -side left -fill both -expand 1 -padx 8 -pady 6");
	}
	case cat {
	CatTheme =>	paneltheme();
	CatLLM =>	panelllm();
	CatTools =>	panelchecks("tool", readtokensor("/tool/_registry", "/tool/tools"), readlines("/tool/tools"));
	CatBudget =>	panelchecks("budget", readtokensor("/tool/_registry", "/tool/budget"), readlines("/tool/budget"));
	CatPaths =>	panelpaths();
	CatPrompts =>	panelprompts();
	CatProfile =>	panelprofile();
	CatMessaging =>	panelmessaging();
	CatSecurity =>	panelsecurity();
	CatAudit =>	panelaudit();
	CatSnapshots =>	panelsnapshots();
	CatWeb =>	panelweb();
	CatSpeech =>	panelspeech();
	CatNetwork =>	panelnetwork();
	CatDisks =>	paneldisks();
	CatUpdates =>	panelupdates();
	CatDevelopers =>	paneldevelopers();
	}
	tk->cmd(top, "update");
	if(mobile){
		tk->cmd(top, sys->sprint(".cv configure -scrollregion {0 0 %s %s}",
			tk->cmd(top, ".content cget -actwidth"), tk->cmd(top, ".content cget -actheight")));
		if(fresh)
			tk->cmd(top, ".cv yview moveto 0");
		tk->cmd(top, "update");
	}
}

# A phone's panel is scrolled by dragging it: a finger that moves more
# than a little is taken from whatever it pressed (which is let go
# outside itself, so nothing is pressed by a scroll) and moves the panel.
dragdown := 0;
dragging := 0;
dragy := 0;
dragoff := 0;
Dragslop: con 24;

dragscroll(p: ref Pointer): int
{
	if(listfirst)
		return 0;
	if(p.buttons == 0){
		dragdown = 0;
		if(dragging){
			dragging = 0;
			return 1;
		}
		return 0;
	}
	if(!dragdown){
		dragdown = 1;
		dragy = p.xy.y;
		return 0;
	}
	h := int tk->cmd(top, ".content cget -actheight");
	v := int tk->cmd(top, ".cv cget -actheight");
	if(!dragging){
		dy := p.xy.y - dragy;
		if(dy < 0)
			dy = -dy;
		if(dy < Dragslop || h <= v)
			return 0;
		dragging = 1;
		tk->pointer(top, Pointer(0, Point(-10000, -10000), p.msec));
		(nil, f) := sys->tokenize(tk->cmd(top, ".cv yview"), " ");
		dragoff = 0;
		if(f != nil)
			dragoff = int (real hd f * real h);
	}
	dragoff -= p.xy.y - dragy;
	dragy = p.xy.y;
	if(dragoff > h - v)
		dragoff = h - v;
	if(dragoff < 0)
		dragoff = 0;
	tk->cmd(top, sys->sprint(".cv yview moveto %g; update", real dragoff / real h));
	return 1;
}

listfirst := 0;		# a phone is showing its list, not a panel
wrappx := 0;		# a phone's panel width: text is broken to fit it
wrapfont: ref Font;

# text broken into lines no wider than a phone's panel (Tk's labels and
# buttons do not wrap); as given anywhere else
wrap(text: string, less: int): string
{
	if(!mobile || wrappx <= 0)
		return text;
	max := wrappx - less;
	out := "";
	line := "";
	(nil, words) := sys->tokenize(text, " ");
	for(; words != nil; words = tl words){
		t := line;
		if(t != "")
			t += " ";
		t += hd words;
		if(line != "" && textpx(t) > max){
			out += line + "\n";
			line = hd words;
		}else
			line = t;
	}
	return out + line;
}

textpx(t: string): int
{
	if(wrapfont != nil)
		return wrapfont.width(t);
	return len t * 22;
}

# header label helper
hdr(name, text: string)
{
	tk->cmd(top, sys->sprint("label .content.%s -anchor w -background %s -foreground %s -text %s",
		name, c_bg, c_fg, tk->quote(text)));
	tk->cmd(top, sys->sprint("pack .content.%s -side top -anchor w -pady 2", name));
}

lbl(name, text: string)
{
	tk->cmd(top, sys->sprint("label .content.%s -anchor w -background %s -foreground %s -text %s",
		name, c_bg, c_dim, tk->quote(wrap(text, 0))));
	tk->cmd(top, sys->sprint("pack .content.%s -side top -anchor w", name));
}

btn(name, text, verb: string)
{
	tk->cmd(top, sys->sprint("button .content.%s -text %s -command {send act %s}",
		name, tk->quote(wrap(text, 24)), verb));
	tk->cmd(top, sys->sprint("pack .content.%s -side top -anchor w -pady 3", name));
}

# ── Panels ─────────────────────────────────────────────────────

# One row per installed theme: a strip of its own colours (background,
# editor, text, accent) and its name. A click anywhere on the row makes
# it the system's theme; the active one is outlined in the accent.
paneltheme()
{
	lt := load Lucitheme Lucitheme->PATH;
	if(lt == nil){
		lbl("terr", sys->sprint("cannot load %s: %r", Lucitheme->PATH));
		return;
	}
	cur := lt->current();
	theme_names = nil;
	for(l := lt->themes(); l != nil; l = tl l){
		a := array[len theme_names + 1] of string;
		a[0:] = theme_names;
		a[len theme_names] = hd l;
		theme_names = a;
	}
	for(i := 0; i < len theme_names; i++){
		th := lt->loadtheme(theme_names[i]);
		if(th == nil)
			continue;
		ring := c_bg;
		if(theme_names[i] == cur)
			ring = c_accent;
		w := sys->sprint(".content.t%d", i);
		tk->cmd(top, sys->sprint("frame %s -background %s -borderwidth 0", w, ring));
		tk->cmd(top, sys->sprint("frame %s.in -background %s", w, c_bg));
		# outlined, so a swatch the panel's own colour still shows
		sw := array[] of {th.bg, th.editbg, th.text, th.accent};
		tk->cmd(top, sys->sprint("frame %s.in.sw -background %s; pack %s.in.sw -side left", w, c_dim, w));
		for(j := 0; j < len sw; j++)
			tk->cmd(top, sys->sprint("frame %s.in.sw.s%d -width 18 -height 18 -background %s;" +
				" pack %s.in.sw.s%d -side left -padx 1 -pady 1", w, j, col(sw[j] >> 8), w, j));
		tk->cmd(top, sys->sprint("label %s.in.name -text %s -background %s -foreground %s;" +
			" pack %s.in.name -side left -padx 8", w, tk->quote(theme_names[i]), c_bg, c_fg, w));
		tk->cmd(top, sys->sprint("pack %s.in -padx 2 -pady 2 -fill x; pack %s -side top -anchor w -fill x -pady 2", w, w));
		parts := array[] of {"", ".in", ".in.name", ".in.sw", ".in.sw.s0", ".in.sw.s1", ".in.sw.s2", ".in.sw.s3"};
		for(k := 0; k < len parts; k++)
			tk->cmd(top, sys->sprint("bind %s%s <ButtonRelease-1> {send act settheme %d}", w, parts[k], i));
	}
	tk->cmd(top, "button .content.tcopy -text {Copy current as new theme} -command {send act themecopy};" +
		" pack .content.tcopy -side top -anchor w -pady 8");
	tk->cmd(top, "button .content.tedit -text {Edit current theme} -command {send act themeedit};" +
		" pack .content.tedit -side top -anchor w");
}

# A copy of the active theme under a new name, in the theme directory
# (the user's own, which the profile binds over the system's), to edit.
copytheme()
{
	lt := load Lucitheme Lucitheme->PATH;
	if(lt == nil)
		return;
	cur := lt->current();
	data := readfile("/lib/lucifer/theme/" + cur);
	if(data == nil){
		flashstatus(sys->sprint("cannot read theme %s: %r", cur));
		return;
	}
	name: string;
	for(n := 1; ; n++){
		name = sys->sprint("%s-%d", cur, n);
		if(sys->stat("/lib/lucifer/theme/" + name).t0 < 0)
			break;
	}
	fd := sys->create("/lib/lucifer/theme/" + name, Sys->OWRITE, 8r644);
	if(fd == nil){
		flashstatus(sys->sprint("cannot create theme %s: %r", name));
		return;
	}
	b := array of byte data;
	if(sys->write(fd, b, len b) != len b){
		flashstatus(sys->sprint("cannot write theme %s: %r", name));
		return;
	}
	flashstatus("new theme " + name + " (a copy of " + cur + "); pick it to use it");
}

panelllm()
{
	(curmode, curbackend, cururl, curmodel, curdial, haskey) := readllmconfig();
	# Seed the mode flag from config on the first build only; after a
	# radio click the flag is authoritative (the on-disk value is stale
	# until Apply).
	if(!llm_mode_set)
		llm_is_remote = curmode == "remote";
	llm_mode_set = 1;
	if(llm_is_remote)
		curmode = "remote";
	else
		curmode = "local";
	# Same for the backend radio: a click rebuilds this panel, which
	# re-reads /lib/ndb/llm — still holding the OLD backend — and the
	# radio would snap back (classic symptom: the user "switches" to a
	# new backend, but Apply writes the old one). When the switch is
	# live, also swap in the new backend's default URL if the on-disk
	# URL is itself just some backend's default, and clear the model —
	# it's almost certainly wrong for the new backend.
	if(llm_backend_sel != "" && llm_backend_sel != curbackend) {
		curbackend = llm_backend_sel;
		if(isdefaulturl(cururl))
			cururl = defaulturlfor(curbackend);
		curmodel = "";
	}
	hdr("connh", "Connection");
	tk->cmd(top, "variable llmmode " + curmode);
	for(i := 0; i < len llm_mode_names; i++)
		tk->cmd(top, sys->sprint(
			"radiobutton .content.m%d -text %s -value %s -variable llmmode" +
			" -background %s -foreground %s -command {send act llmmode}; pack .content.m%d -side top -anchor w",
			i, tk->quote(llm_mode_labels[i]), llm_mode_names[i], c_bg, c_fg, i));

	if(llm_is_remote){
		if(mobile)
			lbl("dialcli", "Claude or Codex CLI:\nrun InferNode on a\ncomputer with one,\nits address below.");
		lbl("diall", "Dial address (tcp!host!port):");
		entryrow("dial", curdial);
		hdr("krh", "Keyring authentication");
		lbl("krs", keyring_status_text());
		btn("krinstall", "Install keyfile from clipboard", "keyinstall");
		if(bioauth != nil && bioauth->available() == Bioauth->AVAIL_OK)
			btn("krbio", "Install + protect with biometric", "keybio");
	} else {
		hdr("bh", "Backend");
		bsel := curbackend;
		tk->cmd(top, "variable llmbackend " + tk->quote(bsel));
		for(i := 0; i < len llm_backend_names; i++)
			tk->cmd(top, sys->sprint(
				"radiobutton .content.b%d -text %s -value %s -variable llmbackend" +
				" -background %s -foreground %s -command {send act llmbackend}; pack .content.b%d -side top -anchor w",
				i, tk->quote(llm_backend_labels[i]), llm_backend_names[i], c_bg, c_fg, i));

		llm_have_synthfs = synthfs_present();
		# CLI gateways: no stack radio (the backend radio IS the
		# choice), but surface llmctl's live view when available so the
		# user can see whether the gate is actually up.
		if(iscligateway(curbackend) && llm_have_synthfs)
			lbl("lstat", readllmstatus_summary());
		if(curbackend == "openai" && llm_have_synthfs){
			lbl("lstat", readllmstatus_summary());
			hdr("sh", "Local stack");
			ssel := llm_stack_index_from_status();
			tk->cmd(top, "variable llmstack " + llm_stack_names[ssel]);
			for(i := 0; i < len llm_stack_names; i++)
				tk->cmd(top, sys->sprint(
					"radiobutton .content.s%d -text %s -value %s -variable llmstack" +
					" -background %s -foreground %s; pack .content.s%d -side top -anchor w",
					i, tk->quote(llm_stack_labels[i]), llm_stack_names[i], c_bg, c_fg, i));
		}
		lbl("urll", "Endpoint URL:");
		entryrow("url", cururl);
		lbl("modell", "Model:");
		entryrow("model", curmodel);

		llm_models = readllmmodels();
		if(llm_models != nil){
			lbl("modlsl", "Available models (tap to choose):");
			# Tk dimensions are PIXELS unless unit-suffixed; 'h' is
			# character heights (libtk/utils.c). The old bare
			# "-height 3" rendered a 3px sliver whose taps walked the
			# selection down one row per click with no way back. Size
			# to the catalogue (capped), scrollbar for long lists.
			nvis := len llm_models;
			if(nvis > 6)
				nvis = 6;
			tk->cmd(top, "frame .content.modlsf -background " + c_bg);
			tk->cmd(top, sys->sprint("listbox .content.modlsf.lb -height %dh -font %s -selectmode browse" +
				" -yscrollcommand {.content.modlsf.sb set}" +
				" -background %s -foreground %s -selectbackground %s -selectforeground %s",
				nvis, SFONT, c_bg, c_fg, c_selbg, c_seltext));
			tk->cmd(top, "scrollbar .content.modlsf.sb -command {.content.modlsf.lb yview}" +
				" -background " + c_bg);
			for(i := 0; i < len llm_models; i++)
				tk->cmd(top, ".content.modlsf.lb insert end " + tk->quote(llm_models[i]));
			if(len llm_models > nvis)
				tk->cmd(top, "pack .content.modlsf.sb -side left -fill y");
			tk->cmd(top, "pack .content.modlsf.lb -side left -fill x -expand 1");
			tk->cmd(top, "pack .content.modlsf -side top -anchor w -fill x");
			tk->cmd(top, "bind .content.modlsf.lb <ButtonRelease-1> {send act llmmodel}");
		}
		# The CLI gateways authenticate with the host CLI's own login
		# (subscription) — no API key involved.
		ks := "API key: not set (add via Keyring app)";
		if(curbackend == "cli")
			ks = "API key: not needed (uses host claude login)";
		else if(curbackend == "codex")
			ks = "API key: not needed (uses host codex login)";
		else if(haskey)
			ks = "API key: configured";
		lbl("keyl", ks);
		ps := "Key persistence: inactive (login skipped)";
		if(secstoreunlocked())
			ps = "Key persistence: active";
		lbl("perl", ps);
	}
	btn("llmapply", "Apply", "llmapply");
}

# An entry with the standard styling, packed full-width.
entryrow(name, val: string)
{
	tk->cmd(top, sys->sprint("entry .content.%s -background %s -foreground %s",
		name, c_bg, c_fg));
	tk->cmd(top, sys->sprint(".content.%s insert end %s", name, tk->quote(val)));
	tk->cmd(top, sys->sprint("pack .content.%s -side top -anchor w -fill x -pady 2", name));
}

# Tools / Budget panels: a checkbutton per known item.
panelchecks(kind: string, all, on: array of string)
{
	if(all == nil || len all == 0)
		all = on;
	if(kind == "tool")
		tool_names = all;
	else
		budget_names = all;
	for(i := 0; i < len all; i++){
		v := sys->sprint("%sv%d", kind, i);
		val := "0";
		if(inlist(all[i], on))
			val = "1";
		tk->cmd(top, sys->sprint("variable %s %s", v, val));
		tk->cmd(top, sys->sprint(
			"checkbutton .content.c%d -text %s -variable %s" +
			" -background %s -foreground %s -command {send act %s %d}; pack .content.c%d -side top -anchor w",
			i, tk->quote(all[i]), v, c_bg, c_fg, kind, i, i));
	}
}

panelpaths()
{
	path_items = readlines("/tool/paths");
	tk->cmd(top, sys->sprint("listbox .content.lb -height 8 -font %s -selectmode browse" +
		" -background %s -foreground %s -selectbackground %s -selectforeground %s",
		SFONT, c_bg, c_fg, c_selbg, c_seltext));
	for(i := 0; i < len path_items; i++)
		tk->cmd(top, ".content.lb insert end " + tk->quote(path_items[i]));
	tk->cmd(top, "pack .content.lb -side top -fill both -expand 1 -pady 2");
	entryrow("padd", "");
	btn("pbind", "Bind", "bind");
	btn("punbind", "Unbind selected", "unbind");
}

panelprompts()
{
	for(i := 0; i < len prompt_files; i++){
		(nil, label) := prompt_files[i];
		lbl(sys->sprint("pl%d", i), label);
		tk->cmd(top, sys->sprint("button .content.pb%d -text {Open in Editor} -command {send act prompt %d};" +
			" pack .content.pb%d -side top -anchor w -pady 3", i, i, i));
	}
}

panelprofile()
{
	lbl("profl", "Startup profile: /lib/sh/profile");
	btn("profb", "Open in Editor", "profile");
}

panelmessaging()
{
	# the buttons first: the list of sources grows with each one
	# registered (calendar's at boot), and would move them
	btn("msge", "Edit Email Account", "msgedit");
	btn("msgr", "Register Email Now", "msgregister");
	lbl("msgc", "Credentials: add an Email Account in the Keyring app.");
	hdr("msgh", "Registered sources:");
	lbl("msgs", readmsgstatus());
}

panelsecurity()
{
	hdr("sech", "YubiKey 2FA — secstore key-slots (AAL3)");
	lbl("secstat", securitystatus());
	lbl("sech1", "Fill what an action needs, then click it. The key blinks for a touch.");
	lbl("sech2", "Enroll/backup: insert ONLY the key being enrolled (unplug the others).");
	secentry("secpass", "secstore password");
	secentry("secrec", "recovery passphrase");
	secentry("secpin", "FIDO2 PIN (blank = touch-only)");
	if(twofaslot != nil && twofaslot->is2fa(getuser2fa())){
		btn("secadd", "Add a backup key", "secaddkey");
		btn("secdis", "Disable 2FA (back to password)", "secdisable");
	} else
		btn("secenr", "Enroll this security key", "secenroll");
	lbl("secres", "");
}

# A masked secret entry with a dim label prefix.
secentry(name, prompt: string)
{
	lbl(name + "l", prompt + ":");
	tk->cmd(top, sys->sprint("entry .content.%s -show * -background %s -foreground %s",
		name, c_bg, c_fg));
	tk->cmd(top, sys->sprint("pack .content.%s -side top -anchor w -fill x -pady 2", name));
}


# ── Auditing panel ─────────────────────────────────────────────
# The tamper-evident audit log (auditfs(4)) + agent provenance
# (auditprov(2)). Enable/disable persist the opt-in marker; the
# services themselves start from the boot profile, so those need a
# relaunch (same pattern as the LLM panel — mounts made from this
# process would not be visible to the rest of the system). Checkpoint
# and Verify act on the LIVE mount and work immediately.

AUDITON: con "/usr/inferno/audit/on";

panelaudit()
{
	hdr("audh", "Tamper-evident audit log");
	lbl("audstat", auditstatus());
	if(fileexists(AUDITON))
		btn("auddis", "Disable auditing (relaunch required)", "auditdisable");
	else
		btn("auden", "Enable auditing (relaunch required)", "auditenable");
	if(fileexists("/mnt/audit/ctl")) {
		btn("audck", "Sign a checkpoint now", "auditck");
		btn("audvf", "Verify the chain now", "auditverify");
	}
	lbl("audsign", "Signing key: run  sh /lib/sh/audit-setup  once in a shell (needs factotum).");
	lbl("audres", "");
}

auditstatus(): string
{
	s := "";
	if(fileexists(AUDITON))
		s = "enabled (marker present)";
	else
		s = "disabled";
	if(fileexists("/mnt/audit/ctl")) {
		head := readfile1("/mnt/audit/head");
		(n, toks) := sys->tokenize(head, " \n");
		if(n >= 2)
			s += sys->sprint("; running, %s records sealed", hd tl toks);
		else
			s += "; running";
		if(len readfile1("/mnt/audit/pubkey") > 0)
			s += "; checkpoints signed";
		else
			s += "; chain-only (no signer key)";
	} else
		s += "; not running this session";
	return s;
}

# ── Web pages panel ────────────────────────────────────────────
# The web engine's settings (page(2)), which Charon and HTML rendered in
# Xenith both follow: the user's lib/charon/settings, a "name value"
# line each, as Charon's ctl takes them.  The engine reads the file
# again when it changes, so a page opened after a change follows it.

websettings := array[] of {
	("images", "on", "click"),
	("fonts", "web", "system"),
	("effects", "on", "off"),
};

webfile(): string
{
	return "/usr/" + eget2("/dev/user") + "/lib/charon/settings";
}

# a setting's value: as the file has it, or its default
webget(name: string): string
{
	for(l := readlines(webfile()); l != nil && len l > 0; l = l[1:]) {
		(n, t) := sys->tokenize(l[0], " \t");
		if(n == 2 && hd t == name)
			return hd tl t;
	}
	for(i := 0; i < len websettings; i++)
		if(websettings[i].t0 == name)
			return websettings[i].t1;
	return nil;
}

webput(vals: array of string)
{
	u := "/usr/" + eget2("/dev/user");
	mkdirp2(u + "/lib");
	mkdirp2(u + "/lib/charon");
	s := "";
	for(i := 0; i < len websettings; i++)
		s += websettings[i].t0 + " " + vals[i] + "\n";
	fd := sys->create(webfile(), Sys->OWRITE, 8r664);
	b := array of byte s;
	if(fd == nil || sys->write(fd, b, len b) != len b)
		flashstatus(sys->sprint("cannot write %s: %r", webfile()));
	else
		flashstatus("pages opened from now on follow this");
}

webcur(): array of string
{
	vals := array[len websettings] of string;
	for(i := 0; i < len websettings; i++)
		vals[i] = webget(websettings[i].t0);
	return vals;
}

webtoggle(name: string)
{
	vals := webcur();
	for(i := 0; i < len websettings; i++)
		if(websettings[i].t0 == name) {
			(nil, a, b) := websettings[i];
			if(vals[i] == a)
				vals[i] = b;
			else
				vals[i] = a;
		}
	webput(vals);
	buildpanel(CatWeb);
}

# for a small device: images when clicked, the system's fonts, no effects
weblight()
{
	webput(array[] of {"click", "system", "off"});
	buildpanel(CatWeb);
}

panelweb()
{
	hdr("webh", "Web pages (Charon, and HTML rendered in Xenith)");
	if(webget("images") == "on") {
		lbl("webis", "Images load with the page.");
		btn("webi", "Load images only when clicked", "webimages");
	} else {
		lbl("webis", "Images load when clicked.");
		btn("webi", "Load images with the page", "webimages");
	}
	if(webget("fonts") == "web") {
		lbl("webfs", "Pages use the fonts they bring.");
		btn("webf", "Use only the system's fonts", "webfonts");
	} else {
		lbl("webfs", "Pages use the system's fonts; theirs are not fetched.");
		btn("webf", "Use the fonts pages bring", "webfonts");
	}
	if(webget("effects") == "on") {
		lbl("webes", "Shadows and filters are drawn.");
		btn("webe", "Draw no shadows or filters", "webeffects");
	} else {
		lbl("webes", "Shadows and filters are not drawn.");
		btn("webe", "Draw shadows and filters", "webeffects");
	}
	hdr("weblh", "For a small device");
	btn("webl", "Light: images when clicked, system fonts, no effects", "weblight");
	lbl("webnote", "Pages opened from now on follow these.");
}

# ── Speech panel ───────────────────────────────────────────────
# speech(4) at /mnt/speech: its own ctl, read and written; speech9p keeps
# what is set (its settings file).  The engine is shown, not set: it
# names a mount, which the boot profile makes.  What an agent or a
# program does (talk, say) is not here.

speechget(): list of (string, string)
{
	st := tread("/mnt/speech/ctl", Waitfile);
	if(st == nil)
		return nil;
	l: list of (string, string);
	(nil, lines) := sys->tokenize(st, "\n");
	for(; lines != nil; lines = tl lines){
		(n, f) := sys->tokenize(hd lines, " ");
		if(n >= 2){
			v := hd tl f;	# the rest of the line: a wake phrase is words
			for(r := tl tl f; r != nil; r = tl r)
				v += " " + hd r;
			l = (hd f, v) :: l;
		}
	}
	return l;
}

speechval(l: list of (string, string), k: string): string
{
	for(; l != nil; l = tl l)
		if((hd l).t0 == k)
			return (hd l).t1;
	return "";
}

# ctl gives engine twice: its directory, then ok or missing
speechengine(l: list of (string, string)): (string, int)
{
	dir := "";
	ok := 0;
	for(; l != nil; l = tl l)
		if((hd l).t0 == "engine")
			case (hd l).t1 {
			"ok" =>	ok = 1;
			"missing" =>	;
			* =>	dir = (hd l).t1;
			}
	return (dir, ok);
}

panelspeech()
{
	hdr("sph", "Speech (/mnt/speech)");
	st := speechget();
	if(st == nil){
		lbl("spnone", "Speech is not running here (/mnt/speech is not mounted).");
		return;
	}
	(eng, ok) := speechengine(st);
	if(ok)
		lbl("spe", "Engine: " + eng + ".");
	else
		lbl("spe", "Engine: " + eng + ": not answering.");
	# what the engine has, where nothing was set here
	ectl := tread(eng + "/ctl", Waitfile);
	if((voice := speechval(st, "voice")) == "")
		voice = ctlval(ectl, "voice");
	if((lang := speechval(st, "lang")) == "")
		lang = ctlval(ectl, "lang");
	hdr("spvh", "Voice");
	# the engine's own, then the catalogue's (fetched, or to fetch)
	(nil, evl) := sys->tokenize(tread(eng + "/voices", Waitfile), "\n");
	vmissing: big;
	(speechvcat, vmissing) = speechvoicecat();
	speechvoices = array[len evl + len speechvcat] of string;
	nv := 0;
	for(; evl != nil; evl = tl evl){
		incat := 0;
		for(i := 0; i < len speechvcat; i++)
			if(voicename(speechvcat[i].t0) == hd evl)
				incat = 1;
		if(incat)
			continue;
		speechvoices[nv] = hd evl;
		if(hd evl == voice)
			modelrow("spv" + string nv, hd evl + " (in use)", builtinvoice(hd evl), nil);
		else
			modelrow("spv" + string nv, hd evl, builtinvoice(hd evl), ("Use", "spvoice " + string nv) :: nil);
		nv++;
	}
	# a voice this machine makes more slowly than it is spoken says so, in its row
	slow := "";
	if((pace := int ctlval(ectl, "ttspace")) > 100)
		slow = sys->sprint("This machine takes %d.%d times as long to make this voice as to say it: answers will come late. A built-in voice keeps up.", pace/100, pace%100/10);
	if(eng == "#W" && hasline(ectl, "tts onnx")){
		for(i := 0; i < len speechvcat; i++){
			(vfile, vtitle, vwhat) := speechvcat[i];
			(vok, nil) := sys->stat("/lib/speech/voices/" + vfile);
			speechvoices[nv] = voicename(vfile);
			if(vok < 0){
				ftext := "Fetch";
				if(vmissing > big (1024*1024))
					ftext = sys->sprint("Fetch (%bd MB)", vmissing / big (1024*1024));
				modelrow("spc" + string nv, vtitle, vwhat, (ftext, "spvfetch " + string i) :: nil);
			}else if(voicename(vfile) == voice){
				if(slow != "")
					vwhat = slow;
				modelrow("spc" + string nv, vtitle + " (in use)", vwhat, ("Remove", "spvremove " + string i) :: nil);
			}
			else
				modelrow("spc" + string nv, vtitle, vwhat,
					("Use", "spvoice " + string nv) :: ("Remove", "spvremove " + string i) :: nil);
			nv++;
		}
	}
	# a voice that could not speak, and what spoke for it
	(nil, el) := sys->tokenize(ectl, "\n");
	vwhy := "";
	for(; el != nil; el = tl el)
		if(len hd el > 6 && (hd el)[0:6] == "voice " && len hd el > 20)
			for(j := 0; j < len hd el - 7; j++)
				if((hd el)[j:j+7] == "; using")
					vwhy = hd el;
	lbl("spvp", vwhy);
	speechrow("spl", "Language", lang, "Set", "splang");
	# the engine's own models, where it has them (#W built with whisper.cpp)
	if(eng != "#W" && hasline(tread(eng + "/ctl", Waitfile), "stt whisper")){
		# the models here are this machine's: an engine elsewhere has its own
		hdr("spmh", "Recognition model");
		lbl("spm", "The engine is not this machine's: its models are kept where it is.");
	}else if(hasline(ectl, "stt whisper") || hasline(ectl, "stt onnx")){
		onnxstt := hasline(ectl, "stt onnx");
		speechmodels = modelfiles();
		cur := speechval(st, "model");
		hdr("spmh", "Recognition model");
		if(len speechmodels == 0)
			lbl("spm", "None yet: nothing is heard until one is fetched.");
		# what can be fetched (speechmodel(1), /lib/speech/catalog), none
		# of it shipped: each with what it is and what can be done with it
		speechcat = speechcatalog();
		listed := array[len speechmodels] of {* => 0};
		for(i := 0; i < len speechcat; i++){
			(name, mb, what) := speechcat[i];
			# a model for a recogniser this engine was built without is not offered
			if(onnxmodel(name) && !onnxstt)
				continue;
			mi := -1;
			for(j := 0; j < len speechmodels; j++)
				if(speechmodels[j] == name){
					mi = j;
					listed[j] = 1;
				}
			t := modelshort(name) + ", " + mb + " MB";
			if(mi < 0)
				modelrow("spc" + string i, t, what, ("Fetch", "spfetch " + string i) :: nil);
			else if(modelinuse(name, cur))
				modelrow("spc" + string i, t + " (in use)", what, ("Remove", "spremove " + string i) :: nil);
			else
				modelrow("spc" + string i, t, what,
					("Use", "spmodel " + string mi) :: ("Remove", "spremove " + string i) :: nil);
		}
		# and what is there that the catalogue does not know
		for(i = 0; i < len speechmodels; i++){
			if(listed[i])
				continue;
			if(modelinuse(speechmodels[i], cur))
				modelrow("spo" + string i, modelshort(speechmodels[i]) + " (in use)", "", nil);
			else
				modelrow("spo" + string i, modelshort(speechmodels[i]), "", ("Use", "spmodel " + string i) :: nil);
		}
		if(speechfetching != nil)
			lbl("spfp", "Fetching " + speechfetching + "...");
		else
			lbl("spfp", "");
	}
	if(speechval(st, "duplex") == "full")
		btn("spd", "Listens while speaking: stop that", "spduplex");
	else
		btn("spd", "Listen while speaking (echo cancelled)", "spduplex");
	hdr("spah", "Agents");
	if(speechval(st, "agentmic") == "on"){
		lbl("spas", "Agents may open the microphone themselves.");
		btn("spa", "Only when I press its key", "spagentmic");
	}else{
		lbl("spas", "Agents hear you only after you press the key.");
		btn("spa", "Let agents open the microphone", "spagentmic");
	}
	hdr("spnh", "Answers");
	ans := speechval(st, "answer");
	case ans {
	"aloud" =>	lbl("spns", "Every answer is said aloud.");
	"silent" =>	lbl("spns", "Answers are shown, never said.");
	* =>
		ans = "voice";
		lbl("spns", "Answers are said when you spoke, shown when you typed.");
	}
	if(ans != "voice")
		btn("spnv", "Say answers when I speak", "spanswer 1");
	if(ans != "aloud")
		btn("spna", "Say every answer", "spanswer 0");
	if(ans != "silent")
		btn("spnq", "Never say answers", "spanswer 2");
	hdr("spwh", "Wake word");
	wk := speechval(st, "wake");
	if(wk == "" || wk == "off"){
		if(mobile)
			lbl("spws", "Off: only the microphone key opens it.");
		else
			lbl("spws", "Off: only the key (Ctrl+Space) opens it.");
		speechrow("spw", "Wake word", "Hey Veltro", "Listen for it", "spwake");
	}else{
		lbl("spws", "On: always listening for \"" + wk + "\" (yellow).");
		if(mobile)
			lbl("spws2", "Speech goes to the engine; only what follows the wake word is kept, as a command.");
		else {
			lbl("spws2", "Speech goes to the engine; only what follows");
			lbl("spws3", "the wake word is kept, as a command.");
		}
		if((why := speechval(st, "standby")) != "")
			lbl("spws4", "Not listening yet: " + why);
		btn("spwb", "Turn it off", "spwakeoff");
	}
	btn("spt", "Say a test sentence", "sptest");
	lbl("spres", "");
}

# the rest of the line of a ctl file that begins with key
ctlval(text, key: string): string
{
	(nil, lines) := sys->tokenize(text, "\n");
	for(; lines != nil; lines = tl lines){
		l := hd lines;
		if(len l > len key + 1 && l[0:len key] == key && l[len key] == ' ')
			return l[len key + 1:];
	}
	return "";
}

# a model of the onnx backend's recogniser (Parakeet), by its name
onnxmodel(name: string): int
{
	return len name > 5 && name[len name - 5:] == ".onnx";
}

modelinuse(name, cur: string): int
{
	return name == cur || cur == "" && name == "ggml-base.en.bin";
}

# ggml-base.en.bin is "base.en" to a person
modelshort(name: string): string
{
	if(len name > 5 && name[0:5] == "ggml-")
		name = name[5:];
	if(len name > 4 && name[len name - 4:] == ".bin")
		name = name[0:len name - 4];
	if(onnxmodel(name))
		name = name[0:len name - 5];
	return name;
}

# a model: its name, what it is, and the buttons for it on one row
modelrow(id, title, what: string, buttons: list of (string, string))
{
	tk->cmd(top, sys->sprint("label .content.%st -anchor w -background %s -foreground %s -text %s",
		id, c_bg, c_fg, tk->quote(wrap(title, 0))));
	tk->cmd(top, sys->sprint("pack .content.%st -side top -anchor w -pady 2", id));
	if(what != "")
		lbl(id + "w", what);
	if(buttons == nil)
		return;
	f := ".content." + id + "f";
	tk->cmd(top, "frame " + f + " -background " + c_bg);
	for(n := 0; buttons != nil; buttons = tl buttons){
		(text, verb) := hd buttons;
		tk->cmd(top, sys->sprint("button %s.b%d -text %s -command {send act %s}", f, n, tk->quote(text), verb));
		tk->cmd(top, sys->sprint("pack %s.b%d -side left -padx 2", f, n));
		n++;
	}
	tk->cmd(top, "pack " + f + " -side top -anchor w -pady 3");
}

# a label, an entry and its button on one row: .content.<name>f.e is the entry
speechrow(name, prompt, val, btext, verb: string)
{
	f := ".content." + name + "f";
	tk->cmd(top, "frame " + f + " -background " + c_bg);
	tk->cmd(top, sys->sprint("label %s.l -width 9w -anchor w -background %s -foreground %s -text %s",
		f, c_bg, c_dim, tk->quote(prompt)));
	tk->cmd(top, sys->sprint("entry %s.e -width 10w -background %s -foreground %s", f, c_bg, c_fg));
	tk->cmd(top, sys->sprint("%s.e insert 0 %s", f, tk->quote(val)));
	tk->cmd(top, sys->sprint("button %s.b -text %s -command {send act %s}", f, tk->quote(btext), verb));
	tk->cmd(top, "pack " + f + ".l " + f + ".e " + f + ".b -side left -padx 2");
	tk->cmd(top, "pack " + f + " -side top -anchor w -pady 2");
}

speechset(k, v: string)
{
	v = strip(v);
	if(v == ""){
		setpanellbl("spres", k + ": nothing given");
		return;
	}
	if((e := twrite("/mnt/speech/ctl", k + " " + v, Waitfile)) != nil)
		setpanellbl("spres", k + ": " + e);
	else
		setpanellbl("spres", k + " is " + v);
}

speechmodels: array of string;
speechcat: array of (string, string, string);	# name, MB, what it is
speechfetching: string;		# the model being fetched, nil if none
speechch: chan of string;	# from the fetch: "progress text", or "done name\nerror"
Speechprog: con "/tmp/speechmodel.progress";

Cmdmod: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

# the catalogue's lines: name bytes sha256 url what
speechcatalog(): array of (string, string, string)
{
	(nil, lines) := sys->tokenize(tread("/lib/speech/catalog", Waitfile), "\n");
	l: list of (string, string, string);
	n := 0;
	for(; lines != nil; lines = tl lines){
		(k, f) := sys->tokenize(hd lines, " \t");
		if(k < 4 || (hd f)[0] == '#')
			continue;
		if(hd f == "voice" || hd f == "part")
			continue;	# speechvoicecat's
		if(hd f == "with")
			continue;	# a file fetched with its model
		if(hd f == "model"){
			f = tl f;
			k--;
		}
		what := "";
		for(w := tl tl tl tl f; w != nil; w = tl w){
			if(what != "")
				what += " ";
			what += hd w;
		}
		l = (hd f, string (big hd tl f / big (1024*1024)), what) :: l;
		n++;
	}
	a := array[n] of (string, string, string);
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return a;
}

# the catalogue's voices (name, title, what it is), and the bytes of
# the parts they share that are not here yet
speechvoicecat(): (array of (string, string, string), big)
{
	(nil, lines) := sys->tokenize(tread("/lib/speech/catalog", Waitfile), "\n");
	l: list of (string, string, string);
	n := 0;
	missing := big 0;
	for(; lines != nil; lines = tl lines){
		(k, f) := sys->tokenize(hd lines, " \t");
		if(k < 5 || (hd f != "voice" && hd f != "part"))
			continue;
		kind := hd f;
		name := hd tl f;
		size := big hd tl tl f;
		if(kind == "part"){
			(ok, d) := sys->stat("/lib/speech/voices/" + name);
			if(ok < 0 || d.length != size)
				missing += size;
			continue;
		}
		what := "";
		for(w := tl tl tl tl tl f; w != nil; w = tl w){
			if(what != "")
				what += " ";
			what += hd w;
		}
		# "Isabella: British, ..."
		title := name;
		for(i := 0; i < len what; i++)
			if(what[i] == ':'){
				title = what[0:i];
				what = strip(what[i+1:]);
				break;
			}
		l = (name, title, what) :: l;
		n++;
	}
	a := array[n] of (string, string, string);
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return (a, missing);
}

# what a person calls a file of the catalogue
fetchtitle(file: string): string
{
	for(i := 0; i < len speechvcat; i++)
		if(speechvcat[i].t0 == file)
			return speechvcat[i].t1;
	if(file == "kokoro-v1.0.onnx")
		return "the voice model";
	# a model's smaller files (name.decoder, name.joiner, name.tokens)
	for(i = len file - 1; i > 0; i--)
		if(file[i] == '.'){
			case file[i:] {
			".decoder" or ".joiner" or ".tokens" =>
				return file[0:i] + "'s other files";
			}
			break;
		}
	if(len file > 5 && file[len file - 5:] == ".json")
		return "the pronouncing dictionary";
	return modelshort(file);
}

# the voices flite has built in
builtinvoice(v: string): string
{
	case v {
	"slt" =>	return "American, a woman's voice (built in)";
	"rms" =>	return "American, a man's voice (built in)";
	"awb" =>	return "Scottish, a man's voice (built in)";
	"kal16" =>	return "American, a man's voice, plain (built in)";
	}
	return "";
}

# foo.bin is the voice foo
voicename(file: string): string
{
	if(len file > 4 && file[len file - 4:] == ".bin")
		return file[0:len file - 4];
	return file;
}

speechvoices: array of string;	# what the Use buttons set, by their number
speechvcat: array of (string, string, string);
speechlbl := "spfp";		# where a fetch says how it goes

speechvoiceuse(i: int)
{
	if(i < 0 || i >= len speechvoices)
		return;
	if((e := twrite("/mnt/speech/ctl", "voice " + speechvoices[i], Waitfile)) != nil){
		setpanellbl("spvp", "voice: " + e);
		return;
	}
	buildpanel(CatSpeech);
	# a voice is chosen by ear: say something in it
	twrite("/mnt/speech/say", "This is how I sound.", Waitfile);
}

speechvoicefetch(i: int)
{
	if(i < 0 || i >= len speechvcat)
		return;
	if(speechfetching != nil){
		setpanellbl("spvp", "Still fetching " + modelshort(speechfetching) + ".");
		return;
	}
	(name, title, nil) := speechvcat[i];
	speechfetching = name;
	speechlbl = "spvp";
	setpanellbl("spvp", "Fetching " + title + "...");
	spawn speechfetchproc(name);
	spawn speechfetchtick(name);
}

speechvoiceremove(i: int)
{
	if(i < 0 || i >= len speechvcat)
		return;
	(name, title, nil) := speechvcat[i];
	if(sys->remove("/lib/speech/voices/" + name) < 0){
		setpanellbl("spvp", sys->sprint("%s: %r", title));
		return;
	}
	# the voice in use gone, the engine's first speaks
	if(speechval(speechget(), "voice") == voicename(name)){
		(nil, vl) := sys->tokenize(tread(speechengine(speechget()).t0 + "/voices", Waitfile), "\n");
		if(vl != nil)
			twrite("/mnt/speech/ctl", "voice " + hd vl, Waitfile);
	}
	buildpanel(CatSpeech);
}

speechfetch(i: int)
{
	if(i < 0 || i >= len speechcat)
		return;
	if(speechfetching != nil){
		setpanellbl("spfp", "Still fetching " + modelshort(speechfetching) + ".");
		return;
	}
	(name, nil, nil) := speechcat[i];
	speechfetching = name;
	speechlbl = "spfp";
	setpanellbl("spfp", "Fetching " + modelshort(name) + "...");
	spawn speechfetchproc(name);
	spawn speechfetchtick(name);
}

speechfetchproc(name: string)
{
	err := "";
	c := load Cmdmod "/dis/speechmodel.dis";
	if(c == nil)
		err = sys->sprint("cannot load speechmodel: %r");
	else {
		c->init(nil, "speechmodel" :: "-p" :: Speechprog :: name :: nil);
	} exception e {
	"*" =>
		err = e;
	}
	speechch <-= "done " + name + "\n" + err;
}

speechfetchtick(name: string)
{
	while(speechfetching == name){
		sys->sleep(1000);
		(k, f) := sys->tokenize(tread(Speechprog, Waitfile), " \n");
		# a voice's fetch names each file it brings
		if(k >= 3 && speechfetching == name)
			speechch <-= sys->sprint("progress Fetching %s: %bd of %bd MB", fetchtitle(hd f),
				big hd tl f / big (1024*1024), big hd tl tl f / big (1024*1024));
	}
}

# in the main loop's process: the only one that draws
speechresult(r: string)
{
	if(len r > 9 && r[0:9] == "progress "){
		if(category == CatSpeech && speechfetching != nil)
			setpanellbl(speechlbl, r[9:]);
		return;
	}
	(nil, l) := sys->tokenize(r, "\n");
	err := "";
	if(l != nil && tl l != nil)
		err = hd tl l;
	name := speechfetching;
	speechfetching = nil;
	if(category != CatSpeech)
		return;
	# a model fetched when the one set is not here is the one to use: a
	# new machine's first is used without another press
	if(err == "" && (onnxmodel(name) && name != "kokoro-v1.0.onnx" || len name > 4 && name[len name - 4:] == ".bin" && len name > 5 && name[0:5] == "ggml-")){
		cur := speechval(speechget(), "model");
		if(cur == "")
			cur = "ggml-base.en.bin";
		(mok, nil) := sys->stat("/lib/speech/models/" + cur);
		if(mok < 0)
			twrite("/mnt/speech/ctl", "model " + name, Waitfile);
	}
	buildpanel(CatSpeech);
	short := fetchtitle(name);
	if(err != "" && len err > 5 && err[0:5] == "fail:")
		err = err[5:];
	if(contains(err, "was not allowed"))
		setpanellbl(speechlbl, short + " was not fetched: " + err + ".");
	else if(err != "")
		setpanellbl(speechlbl, short + " was not fetched: " + err);
	else
		setpanellbl(speechlbl, short + " fetched and checked.");
}

speechremove(i: int)
{
	if(i < 0 || i >= len speechcat)
		return;
	(name, nil, nil) := speechcat[i];
	if(sys->remove("/lib/speech/models/" + name) < 0){
		setpanellbl("spfp", sys->sprint("%s: %r", name));
		return;
	}
	# and the files that are of use only with it
	if(onnxmodel(name)){
		base := "/lib/speech/models/" + name[0:len name - 5];
		sys->remove(base + ".decoder");
		sys->remove(base + ".joiner");
		sys->remove(base + ".tokens");
	}
	# the one in use gone, another that is here is used: a machine with
	# a model is not left hearing nothing
	left := modelfiles();
	if(len left > 0 && modelinuse(name, speechval(speechget(), "model")))
		twrite("/mnt/speech/ctl", "model " + left[0], Waitfile);
	buildpanel(CatSpeech);
	if(len left > 0 && speechval(speechget(), "model") == left[0])
		setpanellbl("spfp", modelshort(name) + " removed; " + modelshort(left[0]) + " is used now.");
}

# the models fetched for the engine's recogniser
modelfiles(): array of string
{
	fd := sys->open("/lib/speech/models", Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of string;
	n := 0;
	for(;;){
		(k, d) := sys->dirread(fd);
		if(k <= 0)
			break;
		for(i := 0; i < k; i++)
			if(len d[i].name > 4 && d[i].name[len d[i].name-4:] == ".bin" || onnxmodel(d[i].name)){
				l = d[i].name :: l;
				n++;
			}
	}
	a := array[n] of string;
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return a;
}

hasline(s, line: string): int
{
	(nil, l) := sys->tokenize(s, "\n");
	for(; l != nil; l = tl l)
		if(hd l == line)
			return 1;
	return 0;
}

speechwake(w: string)
{
	w = strip(w);
	if(w == "")
		w = "Hey Veltro";
	if((e := twrite("/mnt/speech/ctl", "wake " + w, Waitfile)) != nil){
		setpanellbl("spres", "wake word: " + e);
		return;
	}
	buildpanel(CatSpeech);
}

speechmodel(i: int)
{
	if(i < 0 || i >= len speechmodels)
		return;
	if((e := twrite("/mnt/speech/ctl", "model " + speechmodels[i], Waitfile)) != nil){
		setpanellbl("spres", "model: " + e);
		return;
	}
	buildpanel(CatSpeech);
}

speechduplex()
{
	d := "full";
	if(speechval(speechget(), "duplex") == "full")
		d = "half";
	if((e := twrite("/mnt/speech/ctl", "duplex " + d, Waitfile)) != nil){
		setpanellbl("spres", "duplex: " + e);
		return;
	}
	buildpanel(CatSpeech);
}

speechanswer(i: int)
{
	v := "voice";
	if(i == 0)
		v = "aloud";
	else if(i == 2)
		v = "silent";
	if((e := twrite("/mnt/speech/ctl", "answer " + v, Waitfile)) != nil){
		setpanellbl("spres", "answer: " + e);
		return;
	}
	buildpanel(CatSpeech);
}

speechagentmic()
{
	v := "on";
	if(speechval(speechget(), "agentmic") == "on")
		v = "off";
	if((e := twrite("/mnt/speech/ctl", "agentmic " + v, Waitfile)) != nil){
		setpanellbl("spres", "agentmic: " + e);
		return;
	}
	buildpanel(CatSpeech);
}

speechtest()
{
	if((e := twrite("/mnt/speech/say", "This is how I sound.", Waitfile)) != nil)
		setpanellbl("spres", "say: " + e);
	else
		setpanellbl("spres", "Speaking.");
}

# ── Snapshots panel ────────────────────────────────────────────
# Daily vac snapshots of the durable /usr into the local venti store
# (snapd(8)). Enable/disable persist the marker (daemons start at
# boot); Snapshot Now talks to the store over TCP, so it works live
# whenever the store is up.

SNAPON: con "/usr/inferno/snapshots/on";
SNAPLOG: con "/usr/inferno/snapshots/log";

SNAPCLASS: con "/usr/inferno/snapshots/class";
Snapclass: con "snapshots";	# the class Settings makes
Snapperiod: con 90;	# days a key is used: the whole tree is stored again under each new one
Snapkeep: con 365;	# days it is kept after

# A copy kept elsewhere, as offsite(8) lists it.
Scopy: adt {
	kind:	string;
	dir:	string;
	state:	string;
	when:	int;
	lack:	big;
};
snp_copies: array of ref Scopy;
snp_sel: int;
snp_msg: string;
snp_keys: list of string;	# the ring's recovery keys, just made: shown until dismissed
snp_busy: int;
snp_view: int;	# 1: the copies
snpch: chan of string;

panelsnapshots()
{
	# keys just made are shown alone, whole, until they are written down
	if(snp_keys != nil){
		hdr("snph", "Write this down");
		lbl("snpkm", fold(snp_msg));
		i := 0;
		for(k := snp_keys; k != nil; k = tl k){
			(a, b) := halves(hd k);
			hdr(sys->sprint("snpka%d", i), a);
			hdr(sys->sprint("snpkb%d", i), b);
			lbl(sys->sprint("snpkc%d", i++), " ");
		}
		lbl("snpkn", fold("They are not shown again. Without one of them, a snapshot older than the present key's days cannot be read, here or from any copy."));
		btn("snpdone", "I have written them down", "snpdone");
		return;
	}
	class := snapclass();
	if(snp_view == 1 && class != ""){
		panelcopies();
		return;
	}
	snp_view = 0;
	hdr("snph", "Snapshots (venti archive of /usr + config overlays)");
	lbl("snpstat", fold(snapstatus()));
	on := fileexists(SNAPON);
	# Sealing needs the machine's own key kept from one session to the
	# next, which factotum does only where there is a login password.
	cankeep := eget2("/env/ventikeys") != "" && factotumsaves();
	if(!on && class == ""){
		# a first snapshot in clear would stay in the store for good:
		# the ring is made before snapshots begin
		if(cankeep){
			btn("snpee", "Enable daily snapshots, encrypted (relaunch required)", "snpenenc");
			btn("snpen", "Enable without encryption", "snapenable");
		}else{
			lbl("snpenc", fold("Snapshots here cannot be encrypted: this machine keeps no keys between sessions (it has no login password)."));
			btn("snpen", "Enable daily snapshots, not encrypted (relaunch required)", "snapenable");
		}
	}else{
		tk->cmd(top, "frame .content.snpbf -background " + c_bg);
		if(on) {
			dskbtn(".content.snpbf", "d", "Disable (relaunch required)", "snapdisable");
			dskbtn(".content.snpbf", "n", "Snapshot now", "snapnow");
		} else
			dskbtn(".content.snpbf", "e", "Enable daily snapshots (relaunch required)", "snapenable");
		tk->cmd(top, "pack .content.snpbf -side top -anchor w -pady 2");
		hdr("snpeh", "Encryption");
	}
	if(!on && class == "")
		;
	else if(class == ""){
		lbl("snpenc", fold("Not encrypted: whoever has this disk, or a copy of the store, reads every snapshot."));
		if(cankeep)
			btn("snpencb", "Encrypt snapshots", "snpencrypt");
		else
			lbl("snpenc2", fold("They cannot be: this machine keeps no keys between sessions (it has no login password)."));
	}else{
		(period, keep) := snapdays(class);
		if(period < 0)
			lbl("snpenc", fold("Sealed under class " + class + ", which the ring of keys does not have: snapshots fail until it does."));
		else
			lbl("snpenc", fold(sys->sprint("Sealed. A new key every %d days; a snapshot can be read for %d days after its key's last, and then the key can be destroyed.", period, keep)));
		tk->cmd(top, "frame .content.snpdf -background " + c_bg);
		snpfield(".content.snpdf", "snpper", "key used, days:");
		snpfield(".content.snpdf", "snpkeep", "kept after, days:");
		dskbtn(".content.snpdf", "b", "Change", "snpdays");
		tk->cmd(top, "pack .content.snpdf -side top -anchor w -pady 2");
		n := snapexpired();
		if(n > 0){
			lbl("snpexp", fold(sys->sprint("%d key(s) past their days. Destroyed, what they sealed can be read by nobody, from this store or any copy.", n)));
			btn("snpexpb", "Destroy the keys past their days", "snpexpire");
		}
		snp_copies = snapcopies();
		btn("snpcv", copiessummary(), "snpcopies");
	}

	hdr("snplh", "Recent snapshots");
	recent := recentsnapshots();
	if(recent == "")
		recent = "(none yet)";
	lbl("snplist", recent);
	if(class != "")
		lbl("snphint", fold("Scores are in /usr/inferno/snapshots/log. Read one: ventikeys unlock, then mount {vacfs -k <score>} /n/snap"));
	else
		lbl("snphint", fold("Mount one read-only: mount {vacfs -a tcp!127.0.0.1!17034 <score>} /n/snap"));
	lbl("snpres", fold(snp_msg));
}

# the button that leads to the copies, saying how they stand
copiessummary(): string
{
	ring := 0;
	behind := 0;
	for(i := 0; i < len snp_copies; i++){
		c := snp_copies[i];
		if(c.kind == "ring")
			ring++;
		if(c.state != "current")
			behind++;
	}
	if(ring == 0)
		return "Copies elsewhere: none of the keys yet";
	if(behind > 0)
		return sys->sprint("Copies elsewhere: %d of %d not up to date", behind, len snp_copies);
	return sys->sprint("Copies elsewhere: %d, up to date", len snp_copies);
}

# The copies of the store and of the ring kept elsewhere: offsite(8)'s.
panelcopies()
{
	hdr("snph", "Copies of the snapshots kept elsewhere");
	lbl("snpci", fold("Sealed snapshots open only with the ring of keys, which is one file on this disk. Keep a copy of the keys on another disk or machine. The store can be copied too, to anyone: its keeper cannot read it."));
	snp_copies = snapcopies();
	if(len snp_copies == 0)
		lbl("snpcn", "None yet.");
	else{
		if(snp_sel < 0 || snp_sel >= len snp_copies)
			snp_sel = 0;
		tk->cmd(top, sys->sprint("listbox .content.snplb -height %dh -font %s -selectmode browse" +
			" -background %s -foreground %s -selectbackground %s -selectforeground %s",
			dsklbrows(len snp_copies), SFONT, c_bg, c_fg, c_selbg, c_seltext));
		for(i := 0; i < len snp_copies; i++)
			tk->cmd(top, ".content.snplb insert end " + tk->quote(copyline(snp_copies[i])));
		tk->cmd(top, sys->sprint(".content.snplb selection set %d", snp_sel));
		tk->cmd(top, "pack .content.snplb -side top -anchor w -fill x -pady 2");
		tk->cmd(top, "frame .content.snpcc -background " + c_bg);
		dskbtn(".content.snpcc", "n", "Copy now", "snpsync");
		dskbtn(".content.snpcc", "u", "Unlist", "snprm");
		tk->cmd(top, "pack .content.snpcc -side top -anchor w -pady 2");
	}
	dskentry("snpdir", "a directory there:", 0);
	tk->cmd(top, "frame .content.snpcb -background " + c_bg);
	dskbtn(".content.snpcb", "k", "Copy the keys there", "snpaddring");
	dskbtn(".content.snpcb", "s", "Copy the store there", "snpaddstore");
	tk->cmd(top, "pack .content.snpcb -side top -anchor w -pady 2");
	btn("snpback", "Back", "snpback");
	lbl("snpres", fold(snp_msg));
}

# a label and a short entry, side by side in a row
snpfield(row, name, prompt: string)
{
	tk->cmd(top, sys->sprint("label %s.%sl -anchor w -background %s -foreground %s -text %s",
		row, name, c_bg, c_dim, tk->quote(prompt)));
	tk->cmd(top, sys->sprint("entry .content.%s -width 5w -background %s -foreground %s", name, c_bg, c_fg));
	tk->cmd(top, sys->sprint("pack %s.%sl -side left", row, name));
	tk->cmd(top, sys->sprint("pack .content.%s -in %s -side left -padx 2", name, row));
}

# whether factotum has somewhere to save its keys (ventiring's question)
factotumsaves(): int
{
	st := strip(readfile1("/mnt/factotum/secstore"));
	return st != "" && st != "none";
}

# the class snapshots are sealed under: what snapd reads
snapclass(): string
{
	(nil, w) := sys->tokenize(readfile1(SNAPCLASS), " \t\n");
	if(w == nil)
		return "";
	return hd w;
}

# a class's rule, from the ring: class name period n keep n
snapdays(class: string): (int, int)
{
	(out, nil) := runwait("ventikeys" :: "ls" :: nil, nil, 10000);
	for(l := lines(out); l != nil; l = tl l){
		(nf, f) := sys->tokenize(hd l, " ");
		if(nf == 6 && hd f == "class" && hd tl f == class)
			return (int hd tl tl tl f, int hd tl tl tl tl tl f);
	}
	return (-1, -1);
}

# keys past their time and not held, which expire lists and leaves
snapexpired(): int
{
	(out, err) := runwait("ventikeys" :: "expire" :: nil, nil, 10000);
	if(err != nil)
		return 0;
	n := 0;
	for(l := lines(out); l != nil; l = tl l)
		if(hd l != nil)
			n++;
	return n;
}

snapcopies(): array of ref Scopy
{
	(out, nil) := runwait("sh" :: "/lib/sh/offsite" :: nil, nil, 20000);
	l: list of ref Scopy;
	n := 0;
	for(ll := lines(out); ll != nil; ll = tl ll){
		(nf, f) := sys->tokenize(hd ll, " ");
		if(nf != 5)
			continue;
		a := array[5] of string;
		for(i := 0; i < 5; i++){
			a[i] = hd f;
			f = tl f;
		}
		l = ref Scopy(a[0], a[1], a[2], int a[3], big a[4]) :: l;
		n++;
	}
	v := array[n] of ref Scopy;
	for(; l != nil; l = tl l)
		v[--n] = hd l;
	return v;
}

copyline(c: ref Scopy): string
{
	what := "keys";
	if(c.kind == "store")
		what = "store";
	s := what + "  " + c.dir + "  ";
	case c.state {
	"current" =>
		s += "up to date";
	"behind" =>
		s += "BEHIND";
		if(c.kind == "store")
			s += sys->sprint(" by %bd KB", (c.lack + big 1023) / big 1024);
	* =>
		s += "not copied yet";
	}
	return s;
}

snpsay(s: string)
{
	snp_msg = s;
	if(category == CatSnapshots)
		buildpanel(CatSnapshots);
}

snpworker(what: string, argv: list of string, ms: int)
{
	(out, err) := runwait(argv, nil, ms);
	snpch <-= what + "\n" + err + "\n" + out;
}

# a script for sh -c: each word quoted
shq(s: string): string
{
	q := "'";
	for(i := 0; i < len s; i++){
		if(s[i] == '\'')
			q += "'";
		q[len q] = s[i];
	}
	return q + "'";
}

snpaction(verb: string)
{
	if(snp_busy){
		flashstatus("still working on the last change");
		return;
	}
	if(verb == "snpdone"){
		snp_keys = nil;
		snpsay(nil);
		return;
	}
	if(verb == "snpcopies" || verb == "snpback"){
		snp_view = verb == "snpcopies";
		snpsay(nil);
		return;
	}
	if(snp_view == 1 && len snp_copies > 0 && category == CatSnapshots){
		s := tk->cmd(top, ".content.snplb curselection");
		if(s != nil && s[0] != '!')
			snp_sel = int s;
	}
	offsite := "sh /lib/sh/offsite ";
	script: string;
	ms := 60000;
	case verb {
	"snpencrypt" or "snpenenc" =>
		# the ring if there is none (its recovery keys are its output),
		# the class if it has not got it, and then snapd is told
		script = sys->sprint("mkdir -p /usr/inferno/snapshots\n" +
			"if {! ftest -f $ventikeys} {ventikeys init}\n" +
			"have=`{ventikeys ls | grep '^class %s '}\n" +
			"if {~ $#have 0} {ventikeys class %s %d %d}\n" +
			"have=`{ventikeys ls | grep '^class %s '}\n" +
			"if {~ $#have 0} {raise 'fail:no class'} {echo %s > %s}",
			Snapclass, Snapclass, Snapperiod, Snapkeep, Snapclass, Snapclass, SNAPCLASS);
		if(verb == "snpenenc")
			script += "\ntouch " + SNAPON;
	"snpdays" =>
		per := strip(eget(".content.snpper"));
		keep := strip(eget(".content.snpkeep"));
		if(!isdays(per) || int per < 1 || !isdays(keep)){
			snpsay("Days are whole numbers: a key is used for at least 1.");
			return;
		}
		script = "ventikeys class " + shq(snapclass()) + " " + per + " " + keep;
	"snpexpire" =>
		script = "ventikeys expire -y";
	"snpaddring" or "snpaddstore" =>
		dir := strip(eget(".content.snpdir"));
		if(dir == nil || hasblank(dir)){
			snpsay("Name the directory, with no blanks.");
			return;
		}
		kind := "ring";
		if(verb == "snpaddstore")
			kind = "store";
		script = offsite + "add " + kind + " " + shq(dir) + " && " + offsite + "sync " + kind + " " + shq(dir);
		ms = 600000;
	"snpsync" =>
		script = offsite + "sync";
		ms = 600000;
	"snprm" =>
		if(snp_sel < 0 || snp_sel >= len snp_copies)
			return;
		c := snp_copies[snp_sel];
		script = offsite + "rm " + c.kind + " " + shq(c.dir);
	* =>
		return;
	}
	snp_busy = 1;
	snpsay("...");
	spawn snpworker(verb, "sh" :: "-c" :: "load std\n" + script :: nil, ms);
}

isdays(s: string): int
{
	if(s == nil || len s > 5)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

# what\nerror\noutput
snpresult(r: string)
{
	snp_busy = 0;
	l := lines2(r);
	what := hd l;
	err := hd tl l;
	out := tl tl l;
	msg := "";
	# a ring's recovery keys are shown whatever else went wrong: they
	# are printed once, and the ring is there
	if(what == "snpencrypt" || what == "snpenenc"){
		for(o := out; o != nil; o = tl o)
			if(iskey(hd o))
				snp_keys = hd o :: snp_keys;
		snp_keys = rev(snp_keys);
	}
	if(err != nil){
		# the command's own words are its last line of output
		msg = err;
		for(o := out; o != nil; o = tl o)
			if(hd o != nil)
				msg = hd o;
		if(snp_keys != nil)
			msg = "The ring of keys is made, and these are its two recovery keys, each in two lines; but snapshots are not sealed yet: " + msg;
		else if(has(msg, "not sealed"))
			msg = "Not copied: the store still holds snapshots made before they were encrypted, which whoever keeps a copy could read. To copy it, begin a new store: disable snapshots, relaunch, move the folder venti out of .infernode, and enable them again.";
	}else case what {
	"snpenenc" =>
		msg = "Snapshots are on, and sealed: close InferNode and relaunch to begin.";
		if(snp_keys != nil)
			msg += " These are the two recovery keys of the ring that opens them, each in two lines. Keep them in two places.";
	"snpencrypt" =>
		if(snp_keys != nil)
			msg = "Snapshots are sealed from the next one on. These are the two recovery keys of the ring that opens them, each in two lines. Keep them in two places.";
		else
			msg = "Snapshots are sealed from the next one on, under the ring of keys there was already.";
	"snpdays" =>
		msg = "Changed, for the keys made from now on.";
	"snpexpire" =>
		msg = "Destroyed. What those keys sealed can no longer be read.";
	"snpaddring" =>
		msg = "The keys are copied there, and are again each time they change while it is attached.";
	"snpaddstore" =>
		msg = "The store is copied there, and what is added to it each hour while it is attached.";
	"snpsync" =>
		msg = "Up to date.";
	"snprm" =>
		msg = "No longer listed. The copy itself is as it was.";
	}
	snp_msg = msg;
	if(category == CatSnapshots)
		buildpanel(CatSnapshots);
}

has(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

lastline2(l: list of string): string
{
	last := "";
	for(; l != nil; l = tl l)
		if(hd l != nil)
			last = hd l;
	return last;
}

snapstatus(): string
{
	s := "";
	if(fileexists(SNAPON))
		s = "enabled";
	else
		s = "disabled";
	st := readfile1("/usr/inferno/snapshots/status");
	if(st != "")
		s += "; last: " + cutscore(strip(st));
	store := eget2("/env/ventistore");
	if(store != "") {
		(ok, d) := sys->stat(store + "/data");
		if(ok >= 0)
			s += sys->sprint("; store %bd MB", d.length / big (1024*1024));
	}
	return s;
}

cutscore(st: string): string
{
	out := "";
	(nil, w) := sys->tokenize(st, " ");
	for(; w != nil; w = tl w){
		t := hd w;
		if(len t > 24 && t[0:4] == "vac:"){
			tail := "";
			if(t[len t - 1] == ';')
				tail = ";";
			t = t[0:12] + "..." + tail;
		}
		if(out != "")
			out += " ";
		out += t;
	}
	return out;
}

recentsnapshots(): string
{
	a := readlines(SNAPLOG);
	if(a == nil || len a == 0)
		return "";
	first := 0;
	if(len a > 3)
		first = len a - 3;
	s := "";
	for(i := len a - 1; i >= first; i--) {
		if(s != "")
			s += "\n";
		s += shortsnap(a[i]);
	}
	return s;
}

# a line of the log, date time score [class], with the score cut
# short: whole, it is wider than the window
shortsnap(line: string): string
{
	(nf, f) := sys->tokenize(line, " ");
	if(nf < 3)
		return line;
	score := hd tl tl f;
	if(len score > 20)
		score = score[0:20] + "...";
	s := hd f + " " + hd tl f + " " + score;
	if(nf > 3)
		s += " sealed";
	else
		s += " in clear";
	return s;
}

doauditenable()
{
	mkdirp2("/usr/inferno");
	mkdirp2("/usr/inferno/audit");
	if(touchfile(AUDITON))
		flashstatus("auditing enabled — close InferNode and relaunch");
	else
		flashstatus(sys->sprint("cannot create marker: %r"));
	buildpanel(CatAudit);
}

doauditdisable()
{
	if(sys->remove(AUDITON) < 0)
		flashstatus(sys->sprint("cannot remove marker: %r"));
	else
		flashstatus("auditing disabled — close InferNode and relaunch");
	buildpanel(CatAudit);
}

doauditck()
{
	if((e := twrite("/mnt/audit/ctl", "checkpoint", Waitslow)) != nil)
		setpanellbl("audres", "checkpoint failed: " + e);
	else
		setpanellbl("audres", "checkpoint signed");
}

doauditverify()
{
	setpanellbl("audres", "verify: " + strip(tread("/mnt/audit/verify", Waitslow)));
}

dosnapenable()
{
	mkdirp2("/usr/inferno");
	mkdirp2("/usr/inferno/snapshots");
	if(touchfile(SNAPON))
		flashstatus("daily snapshots enabled — close InferNode and relaunch");
	else
		flashstatus(sys->sprint("cannot create marker: %r"));
	buildpanel(CatSnapshots);
}

dosnapdisable()
{
	if(sys->remove(SNAPON) < 0)
		flashstatus(sys->sprint("cannot remove marker: %r"));
	else
		flashstatus("daily snapshots disabled — close InferNode and relaunch");
	buildpanel(CatSnapshots);
}

dosnapnow()
{
	snapd := load Runnable "/dis/snapd.dis";
	if(snapd == nil) {
		setpanellbl("snpres", sys->sprint("cannot load snapd: %r"));
		return;
	}
	setpanellbl("snpres", "snapshotting...");
	tk->cmd(top, "update");
	{
		snapd->init(nil, "snapd" :: "-1" :: nil);
	} exception {
	* =>
		setpanellbl("snpres", "snapshot failed — is the store running? " + strip(readfile1("/usr/inferno/snapshots/status")));
		return;
	}
	buildpanel(CatSnapshots);
	flashstatus("snapshot taken");
}

# ── shared small helpers for the two panels ────────────────────

fileexists(p: string): int
{
	return texists(p);
}

readfile1(p: string): string
{
	return tread(p, Waitfile);
}

# ── Files that are services ────────────────────────────────────
#
# What Settings shows comes from file servers (llmsrv, factotum, msg9p,
# audit, tools9p), and its panels are built in its one loop: a server
# that does not answer must not stop the window.  Each read, write and
# stat is made by a proc of its own and waited for so long; one that
# never returns is left behind, to go with the process group.

Waitfile: con 2000;
Waitctl: con 5000;
Waitslow: con 60000;	# audit's verify and checkpoint do real work
Waitjoin: con 150000;	# wifi's join: 90 s for the key, 30 for an address
Waitllmctl: con 90000;	# llmctl starts a stack (a minute, cold)

#
# The timed helpers say who they are on pidc first, so that a wait that
# gives up on one can kill it: one left blocked on a server that never
# answers was a proc for every look at the panel, for good.
#
reader(pidc: chan of int, path: string, c: chan of (string, string))
{
	pidc <-= sys->pctl(0, nil);
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil) {
		c <-= (nil, sys->sprint("%r"));
		return;
	}
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		c <-= (nil, sys->sprint("%r"));
	else
		c <-= (string buf[:n], nil);
}

writer(pidc: chan of int, path, data: string, c: chan of (string, string))
{
	pidc <-= sys->pctl(0, nil);
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil) {
		c <-= (nil, sys->sprint("%r"));
		return;
	}
	b := array of byte data;
	if(sys->write(fd, b, len b) != len b)
		c <-= (nil, sys->sprint("%r"));
	else
		c <-= (nil, nil);
}

statter(pidc: chan of int, path: string, c: chan of (string, string))
{
	pidc <-= sys->pctl(0, nil);
	if(sys->stat(path).t0 < 0)
		c <-= (nil, "no");
	else
		c <-= (nil, nil);
}

after(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# the same, killing the helpers whose pids are in pids when it gives up:
# a pid as itself, a negative one as the group it leads (a command run
# in a group of its own; the helpers are in Settings's, which a killgrp
# of theirs would end)
twaitk(c: chan of (string, string), pids: list of int, path: string, ms: int): (string, string)
{
	t := chan[1] of int;
	spawn after(t, ms);
	alt {
	r := <-c =>
		return r;
	<-t =>
		for(; pids != nil; pids = tl pids)
			if(hd pids < 0)
				killgrp(-hd pids);
			else
				kill(hd pids);
		e := "no answer from " + path;
		flashstatus(e);
		sys->fprint(stderr, "settings: %s\n", e);
		return (nil, e);
	}
}

tread(path: string, ms: int): string
{
	c := chan[1] of (string, string);
	pidc := chan of int;
	spawn reader(pidc, path, c);
	(s, nil) := twaitk(c, <-pidc :: nil, path, ms);
	return s;
}

# nil, or why not
twrite(path, data: string, ms: int): string
{
	c := chan[1] of (string, string);
	pidc := chan of int;
	spawn writer(pidc, path, data, c);
	(nil, e) := twaitk(c, <-pidc :: nil, path, ms);
	return e;
}

texists(path: string): int
{
	c := chan[1] of (string, string);
	pidc := chan of int;
	spawn statter(pidc, path, c);
	(nil, e) := twaitk(c, <-pidc :: nil, path, Waitfile);
	return e == nil;
}

eget2(p: string): string
{
	return strip(readfile1(p));
}

touchfile(p: string): int
{
	fd := sys->create(p, Sys->OWRITE, 8r644);
	return fd != nil;
}

mkdirp2(p: string)
{
	sys->create(p, Sys->OREAD, Sys->DMDIR | 8r755);
}

setpanellbl(name, text: string)
{
	tk->cmd(top, sys->sprint(".content.%s configure -text %s", name, tk->quote(wrap(text, 0))));
	tk->cmd(top, "update");
	if(!mobile || listfirst)
		return;
	# a phone's panel is scrolled: what was just said is brought into view
	h := int tk->cmd(top, ".content cget -actheight");
	v := int tk->cmd(top, ".cv cget -actheight");
	tk->cmd(top, sys->sprint(".cv configure -scrollregion {0 0 %s %d}",
		tk->cmd(top, ".content cget -actwidth"), h));
	if(text == "" || h <= 0)
		return;
	y := int tk->cmd(top, sys->sprint(".content.%s cget -acty", name));
	lh := int tk->cmd(top, sys->sprint(".content.%s cget -actheight", name));
	(nil, f) := sys->tokenize(tk->cmd(top, ".cv yview"), " ");
	off := 0;
	if(f != nil)
		off = int (real hd f * real h);
	if(y + lh > off + v)
		off = y + lh - v;
	else if(y < off)
		off = y;
	else
		return;
	tk->cmd(top, sys->sprint(".cv yview moveto %g; update", real off / real h));
}

# ── Disks panel ────────────────────────────────────────────────
# The user's encrypted volumes (volumes(8), diskcrypt(4)): what there
# is, how each opens, its keys.  A client of the commands: the list is
# lib/sh/volumes', a volume's slots are disk/crypt ls's, and every
# change is disk/crypt's, run by a worker of its own (a security key is
# waited for for a minute) that reports on dskch.
#
# A volume is not opened or locked from here: a mount made by Settings
# is Settings' own.  It is opened at login (volumes login), or in a
# shell.

Dvol: adt {
	dev:	string;
	dir:	string;
	fs:	string;
	state:	string;
	kept:	int;
};
dsk_vols: array of ref Dvol;
dsk_sel: int;
dsk_result: string;
dsk_keys: list of string;	# just made: shown until dismissed
dsk_busy: int;
dskch: chan of string;
Waitkey: con 150000;	# a security key touched twice, a minute each

paneldisks()
{
	# keys just made are shown alone, whole, until they are written down
	if(dsk_keys != nil){
		hdr("dskh", "Write this down");
		lbl("dskkm", fold(dsk_result));
		i := 0;
		for(k := dsk_keys; k != nil; k = tl k){
			(a, b) := halves(hd k);
			hdr(sys->sprint("dskka%d", i), a);
			hdr(sys->sprint("dskkb%d", i), b);
			lbl(sys->sprint("dskkc%d", i++), " ");
		}
		lbl("dskkn", fold("It is not shown again. Without a key that opens it, what a volume holds is lost."));
		btn("dskdone", "I have written it down", "dskdone");
		return;
	}
	hdr("dskh", "Encrypted volumes");
	lbl("dskhost", fold(dskhost()));
	dsk_vols = dskvolumes();
	if(len dsk_vols == 0)
		lbl("dsknone", "None listed. A disk, partition or file is made one below.");
	else{
		if(dsk_sel < 0 || dsk_sel >= len dsk_vols)
			dsk_sel = 0;
		tk->cmd(top, sys->sprint("listbox .content.dsklb -height %dh -font %s -selectmode browse" +
			" -background %s -foreground %s -selectbackground %s -selectforeground %s",
			dsklbrows(len dsk_vols), SFONT, c_bg, c_fg, c_selbg, c_seltext));
		for(i := 0; i < len dsk_vols; i++){
			v := dsk_vols[i];
			tk->cmd(top, ".content.dsklb insert end " +
				tk->quote(v.dev + " at " + v.dir + " (" + v.fs + "): " + v.state));
		}
		tk->cmd(top, sys->sprint(".content.dsklb selection set %d", dsk_sel));
		tk->cmd(top, "bind .content.dsklb <ButtonRelease-1> +{send act dsksel}");
		tk->cmd(top, "pack .content.dsklb -side top -anchor w -fill x -pady 2");
		v := dsk_vols[dsk_sel];
		if(v.state != "absent")
			lbl("dskl", fold(dskslots(v.dev)));
		else
			lbl("dskl", "the device is not there");
		tk->cmd(top, "frame .content.dskb -background " + c_bg);
		if(v.kept)
			dskbtn(".content.dskb", "f", "At login: opens", "dskforget");
		else
			dskbtn(".content.dskb", "k", "At login: locked", "dskkeep");
		dskbtn(".content.dskb", "r", "Add recovery key", "dskrec");
		dskbtn(".content.dskb", "s", "Add security key", "dsksk");
		tk->cmd(top, "pack .content.dskb -side top -anchor w -pady 2");
		tk->cmd(top, "frame .content.dskc -background " + c_bg);
		dskbtn(".content.dskc", "d", "Remove key", "dskdel");
		dskbtn(".content.dskc", "u", "Unlist", "dskrm");
		dskbtn(".content.dskc", "p", "Add password", "dskpw");
		tk->cmd(top, "pack .content.dskc -side top -anchor w -pady 2");
		lbl("dskal", "To change these give a recovery key, or none and");
		lbl("dskal2", "touch a security key when it blinks.");
		dskentry("dskkey", "recovery key:", 1);
		dskentry("dskname", "name of the key to add or remove:", 0);
		dskentry("dskpass", "password to add (8 characters or more):", 1);
	}
	dskentry("dskdev", "device, which must be empty:", 0);
	dskentry("dskdir", "directory its files appear at:", 0);
	btn("dsknew", "Make a new encrypted volume", "dsknew");
	lbl("dskres", fold(dsk_result));
}

# a recovery key in two lines, cut between its groups
halves(k: string): (string, string)
{
	n := len k / 2;
	n -= n % 5;
	if(n <= 0 || n >= len k)
		return (k, "");
	return (k[0:n-1], k[n:]);
}

# (a row is taller than a line of its font)
dsklbrows(n: int): int
{
	if(n <= 1)
		return 1;
	if(n > 3)
		n = 3;
	return n + 1;
}

# a label and its entry on one row
dskentry(name, prompt: string, secret: int)
{
	row := ".content." + name + "f";
	tk->cmd(top, "frame " + row + " -background " + c_bg);
	tk->cmd(top, sys->sprint("label %s.l -anchor w -background %s -foreground %s -text %s",
		row, c_bg, c_dim, tk->quote(prompt)));
	show := "";
	if(secret)
		show = " -show *";
	tk->cmd(top, sys->sprint("entry .content.%s%s -background %s -foreground %s", name, show, c_bg, c_fg));
	if(mobile){
		tk->cmd(top, "pack " + row + ".l -side top -anchor w");
		tk->cmd(top, "pack " + row + " -side top -anchor w -fill x");
		tk->cmd(top, "pack .content." + name + " -side top -anchor w -fill x -pady 2");
	}else{
		tk->cmd(top, "pack " + row + ".l -side left");
		tk->cmd(top, "pack .content." + name + " -in " + row + " -side left -fill x -expand 1");
		tk->cmd(top, "pack " + row + " -side top -anchor w -fill x -pady 2");
	}
}

# The desktop's window is as wide as it is made: a line is folded at
# some sixty characters there (a phone's labels are wrapped to its
# width by lbl).
Foldat: con 52;
fold(s: string): string
{
	if(mobile)
		return s;
	out := "";
	for(l := lines(s); l != nil; l = tl l){
		line := "";
		(nil, w) := sys->tokenize(hd l, " ");
		for(; w != nil; w = tl w){
			if(line != "" && len line + 1 + len hd w > Foldat){
				out += line + "\n";
				line = hd w;
			}else if(line == "")
				line = hd w;
			else
				line += " " + hd w;
		}
		out += line;
		if(tl l != nil)
			out += "\n";
	}
	return out;
}

dskbtn(row, name, text, verb: string)
{
	tk->cmd(top, sys->sprint("button %s.%s -text %s -command {send act %s}", row, name, tk->quote(text), verb));
	tk->cmd(top, sys->sprint("pack %s.%s -side left -padx 2", row, name));
}

# whether the host's disk, where a hosted machine's files are, is encrypted
dskhost(): string
{
	(out, nil) := runwait("sh" :: "/lib/sh/hostcrypt" :: nil, nil, 8000);
	(n, f) := sys->tokenize(lastline(out), " ");
	if(n == 0)
		return "This machine's own files: cannot tell whether the host's disk is encrypted.";
	rest := "";
	for(l := tl f; l != nil; l = tl l)
		rest += " " + hd l;
	board := 0;
	fd := sys->open("/env/emuhost", Sys->OREAD);
	if(fd == nil)
		board = 1;
	fd = nil;
	case hd f {
	"on" =>
		if(board)
			return "This machine's own files are on an encrypted " + rest[1:] + ", opened by its password at boot.";
		return "This machine's own files are on the host's disk, which is encrypted (" + rest[1:] + ").";
	"off" =>
		if(board)
			return "This machine's own files are in clear (" + rest[1:] + "): whoever takes it reads them. See docs/DISK-ENCRYPTION.md, A board's own disk.";
		return "This machine's own files are on the host's disk, which is NOT encrypted: turn on the host's disk encryption.";
	"none" =>
		return "There is no telling what this machine's own files are on: what is not on a volume below may be in clear.";
	}
	return "This machine's own files are on the host's disk: it would not say whether it is encrypted (" + rest[1:] + ").";
}

dskvolumes(): array of ref Dvol
{
	(out, nil) := runwait("sh" :: "-n" :: "/lib/sh/volumes" :: nil, nil, 10000);
	l: list of ref Dvol;
	n := 0;
	for(ll := lines(out); ll != nil; ll = tl ll){
		(nf, f) := sys->tokenize(hd ll, " ");
		if(nf != 5)
			continue;
		a := array[5] of string;
		for(i := 0; i < 5; i++){
			a[i] = hd f;
			f = tl f;
		}
		l = ref Dvol(a[0], a[1], a[2], a[3], a[4] == "kept") :: l;
		n++;
	}
	v := array[n] of ref Dvol;
	for(; l != nil; l = tl l)
		v[--n] = hd l;
	return v;
}

# a volume's keys, by name and kind
dskslots(dev: string): string
{
	(out, err) := runwait("disk/crypt" :: "ls" :: dev :: nil, nil, 8000);
	if(err != nil)
		return "its keys cannot be listed: " + err;
	s := "";
	for(l := lines(out); l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n < 3 || hd f != "slot")
			continue;
		if(s != nil)
			s += ", ";
		s += hd tl f;
		if(hd tl tl f == "device")
			s += " (security key)";
	}
	if(s == nil)
		return "no keys listed";
	return "keys: " + s;
}

dskaction(verb: string)
{
	if(dsk_busy){
		flashstatus("still at work on the last one");
		return;
	}
	if(verb == "dskdone"){
		dsk_keys = nil;
		dsk_result = nil;
		buildpanel(CatDisks);
		return;
	}
	if(verb == "dsknew"){
		dev := strip(eget(".content.dskdev"));
		dir := strip(eget(".content.dskdir"));
		if(dev == nil || dir == nil){
			dsksay("Name the device and the directory.");
			return;
		}
		if(hasblank(dev) || hasblank(dir)){
			dsksay("A name with a blank in it cannot be listed.");
			return;
		}
		dsk_busy = 1;
		dsksay("Making " + dev + " a volume ...");
		spawn dskworker("new", "sh" :: "-n" :: "/lib/sh/volumes" :: "new" :: dev :: dir :: nil, nil, 120000);
		return;
	}
	if(len dsk_vols > 0){
		s := tk->cmd(top, ".content.dsklb curselection");
		if(s != nil && s[0] >= '0' && s[0] <= '9')
			dsk_sel = int s;
	}
	if(verb == "dsksel"){
		buildpanel(CatDisks);
		return;
	}
	if(dsk_sel < 0 || dsk_sel >= len dsk_vols)
		return;
	v := dsk_vols[dsk_sel];
	if(verb == "dskrm"){
		dsk_busy = 1;
		spawn dskworker("rm", "sh" :: "-n" :: "/lib/sh/volumes" :: "rm" :: v.dev :: nil, nil, 10000);
		return;
	}
	if(verb == "dskforget"){
		dsk_busy = 1;
		spawn dskworker("forget", "disk/crypt" :: "forget" :: v.dev :: nil, nil, 10000);
		return;
	}
	# the rest open the volume first: by the recovery key given, or by
	# what disk/crypt tries with none (the kept key, a security key)
	key := strip(eget(".content.dskkey"));
	name := strip(eget(".content.dskname"));
	tk->cmd(top, ".content.dskkey delete 0 end");
	pass := eget(".content.dskpass");
	tk->cmd(top, ".content.dskpass delete 0 end");
	auth: list of string;
	input: string;
	if(key != nil){
		auth = "-r" :: nil;
		input = key + "\n";
	}
	argv: list of string;
	what := "";
	case verb {
	"dskkeep" =>
		what = "keep";
		argv = "disk/crypt" :: "keep" :: append2(auth, v.dev :: nil);
	"dskrec" or "dsksk" or "dskdel" or "dskpw" =>
		if(name == nil || hasblank(name)){
			dsksay("Give the key a name, one word.");
			return;
		}
		case verb {
		"dskrec" =>
			what = "recovery";
			argv = "disk/crypt" :: "slot" :: "recovery" :: append2(auth, v.dev :: name :: nil);
		"dsksk" =>
			what = "seckey";
			argv = "disk/crypt" :: "slot" :: "add" :: append2(auth, v.dev :: name :: nil);
		"dskpw" =>
			# a password is guessed at by whoever holds the disk: as
			# long as keyslot(2) takes, and said to be the weakest key
			if(len pass < 8){
				dsksay("A password is 8 characters or more.");
				return;
			}
			what = "password";
			argv = "disk/crypt" :: "slot" :: "password" :: append2(auth, v.dev :: name :: nil);
			input += pass + "\n";
		"dskdel" =>
			what = "del";
			argv = "disk/crypt" :: "slot" :: "rm" :: append2(auth, v.dev :: name :: nil);
		}
	* =>
		return;
	}
	dsk_busy = 1;
	if(key == nil)
		dsksay("Touch the security key when it blinks ...");
	else
		dsksay("...");
	spawn dskworker(what, argv, input, Waitkey);
}

rev(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

append2(a, b: list of string): list of string
{
	r: list of string;
	for(; a != nil; a = tl a)
		r = hd a :: r;
	for(; r != nil; r = tl r)
		b = hd r :: b;
	return b;
}

hasblank(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ' || s[i] == '\t' || s[i] == '\n')
			return 1;
	return 0;
}

dsksay(s: string)
{
	dsk_result = s;
	if(category == CatDisks)
		buildpanel(CatDisks);
}

dskworker(what: string, argv: list of string, input: string, ms: int)
{
	(out, err) := runwait(argv, input, ms);
	dskch <-= what + "\n" + err + "\n" + out;
}

# what\nerror\noutput
dskresult(r: string)
{
	dsk_busy = 0;
	l := lines2(r);
	what := hd l;
	err := hd tl l;
	out := tl tl l;
	msg := "";
	if(err != nil){
		# the command's own words are its last line of output
		msg = err;
		for(o := out; o != nil; o = tl o)
			if(hd o != nil)
				msg = hd o;
	}else case what {
	"new" =>
		msg = "The volume is made. These are its two recovery keys, each in two lines: either opens it. Keep them in two places.";
		for(o := out; o != nil; o = tl o)
			if(iskey(hd o))
				dsk_keys = hd o :: dsk_keys;
		dsk_keys = append2(nil, rev(dsk_keys));
	"recovery" =>
		msg = "The new recovery key, which opens it from now on (one key, in two lines):";
		for(o := out; o != nil; o = tl o)
			if(iskey(hd o))
				dsk_keys = hd o :: dsk_keys;
	"seckey" =>
		msg = "The security key now opens it.";
	"password" =>
		msg = "The password now opens it. Whoever has the disk can try passwords against it: a recovery or security key is stronger.";
	"del" =>
		msg = "That key no longer opens it.";
	"keep" =>
		msg = "It opens at login from now on: its key is kept with your other keys.";
	"forget" =>
		msg = "Its key is no longer kept: it opens by a recovery or security key.";
	"rm" =>
		msg = "No longer listed. The volume itself is as it was.";
	}
	dsk_result = msg;
	if(category == CatDisks)
		buildpanel(CatDisks);
}

# a recovery key as disk/crypt prints one: groups of four hex digits
iskey(s: string): int
{
	if(len s < 40)
		return 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(i%5 == 4){
			if(c != '-')
				return 0;
		}else if(!(c >= '0' && c <= '9' || c >= 'a' && c <= 'f'))
			return 0;
	}
	return 1;
}

# lines, the empty ones kept
lines2(s: string): list of string
{
	r: list of string;
	j := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n'){
			r = s[j:i] :: r;
			j = i+1;
		}
	r = s[j:] :: r;
	l: list of string;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	while(len l < 3)
		l = append2(l, "" :: nil);
	return l;
}

# ── Action dispatch ────────────────────────────────────────────

handleaction(a: string)
{
	(nil, toks) := sys->tokenize(a, " ");
	if(toks == nil)
		return;
	tok := hd toks;
	arg := -1;
	if(tl toks != nil)
		arg = int hd tl toks;
	if((len tok > 4 && tok[0:4] == "wifi") || (len tok > 2 && tok[0:2] == "bt")){
		netaction(tok);
		return;
	}
	if(len tok > 3 && tok[0:3] == "dsk"){
		dskaction(tok);
		return;
	}
	if(len tok > 3 && tok[0:3] == "snp"){
		snpaction(tok);
		return;
	}
	case tok {
	"back" =>
		showlist();
	"cat" =>
		s := tk->cmd(top, ".cats.lb curselection");
		if(s != nil && len s > 0 && s[0] >= '0' && s[0] <= '9')
			buildpanel(int s);
	"settheme" =>
		if(arg >= 0 && arg < len theme_names){
			applytheme(theme_names[arg]);
			buildpanel(CatTheme);
		}
	"themecopy" =>
		copytheme();
		buildpanel(CatTheme);
	"themeedit" =>
		lt := load Lucitheme Lucitheme->PATH;
		if(lt != nil)
			openineditor("/lib/lucifer/theme/" + lt->current(), 0);
	"llmmode" =>
		llm_is_remote = tkv("llmmode") == "remote";
		buildpanel(CatLLM);
	"llmbackend" =>
		# Remember the click before rebuilding — the rebuild re-reads
		# /lib/ndb/llm and would otherwise snap the radio back.
		llm_backend_sel = tkv("llmbackend");
		buildpanel(CatLLM);
	"llmmodel" =>
		s := tk->cmd(top, ".content.modlsf.lb curselection");
		if(s != nil && len s > 0 && s[0] >= '0' && s[0] <= '9' && llm_models != nil){
			i := int s;
			if(i >= 0 && i < len llm_models){
				tk->cmd(top, ".content.model delete 0 end");
				tk->cmd(top, ".content.model insert end " + tk->quote(llm_models[i]));
			}
		}
	"llmapply" =>	applyllm();
	"keyinstall" =>	install_keyring_from_snarf();
	"keybio" =>	install_keyring_to_biometric();
	"tool" =>
		if(arg >= 0 && arg < len tool_names)
			applytool(tool_names[arg], int tkv(sys->sprint("toolv%d", arg)));
	"budget" =>
		if(arg >= 0 && arg < len budget_names)
			applybudget(budget_names[arg], int tkv(sys->sprint("budgetv%d", arg)));
	"bind" =>	dobindpath();
	"unbind" =>	dounbindpath();
	"prompt" =>
		if(arg >= 0 && arg < len prompt_files){
			(path, nil) := prompt_files[arg];
			openineditor(path, 0);
		}
	"profile" =>
		openineditor("/lib/sh/profile", 0);
		flashstatus("restart required for profile changes");
	"msgedit" =>	openineditor("/lib/veltro/sources/email.conf", 1);
	"msgregister" =>	doregisteremail();
	"auditenable" =>	doauditenable();
	"auditdisable" =>	doauditdisable();
	"auditck" =>	doauditck();
	"auditverify" =>	doauditverify();
	"webimages" =>	webtoggle("images");
	"webfonts" =>	webtoggle("fonts");
	"webeffects" =>	webtoggle("effects");
	"weblight" =>	weblight();
	"spvoice" =>	speechvoiceuse(arg);
	"spvfetch" =>	speechvoicefetch(arg);
	"spvremove" =>	speechvoiceremove(arg);
	"splang" =>	speechset("lang", eget(".content.splf.e"));
	"spduplex" =>	speechduplex();
	"spagentmic" =>	speechagentmic();
	"spmodel" =>	speechmodel(arg);
	"spfetch" =>	speechfetch(arg);
	"spremove" =>	speechremove(arg);
	"spanswer" =>	speechanswer(arg);
	"spwake" =>	speechwake(eget(".content.spwf.e"));
	"spwakeoff" =>	speechwake("off");
	"sptest" =>	speechtest();
	"snapenable" =>	dosnapenable();
	"snapdisable" =>	dosnapdisable();
	"snapnow" =>	dosnapnow();
	"updpaste" =>	updpaste();
	"devlook" =>	devlook(eget(".content.devwhat"));
	"devdo" =>	devdo(eget(".content.devpass"), eget(".content.devpin"));
	"devback" =>	devforget(); buildpanel(CatDevelopers);
	"updenrol" =>	updenrol(eget(".content.updcode"));
	"updpause" =>	updpause(1);
	"updresume" =>	updpause(0);
	"updstricton" =>	updstrict(1, "", "");
	"updstrictoff" =>	updstrict(0, eget(".content.updspass"), eget(".content.updspin"));
	"secenroll" =>	doenroll2fa();
	"secaddkey" =>	doaddkey2fa();
	"secdisable" =>	dodisable2fa();
	}
}

# read tokens from `prim`, falling back to the lines of `fallback`.
readtokensor(prim, fallback: string): array of string
{
	a := readtokens(prim);
	if(a == nil || len a == 0)
		a = readlines(fallback);
	return a;
}

# ── Security (YubiKey 2FA) ────────────────────────────────────

getuser2fa(): string
{
	fd := sys->open("/dev/user", Sys->OREAD);
	if(fd == nil)
		return "inferno";
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "inferno";
	return string buf[0:n];
}

securitystatus(): string
{
	if(twofaslot == nil)
		return "2FA module unavailable";
	user := getuser2fa();
	enrolled := "NOT enrolled (password-only)";
	if(twofaslot->is2fa(user))
		enrolled = "ENROLLED (key-slot protected)";
	return sys->sprint("Account \"%s\": %s", user, enrolled);
}

setsecresult(s: string)
{
	tk->cmd(top, ".content.secres configure -text " + tk->quote(s));
	tk->cmd(top, "update");
}

tohex2fa(a: array of byte): string
{
	h := "0123456789abcdef";
	s := "";
	for(i := 0; i < len a; i++) {
		s[len s] = h[(int a[i] >> 4) & 16rf];
		s[len s] = h[int a[i] & 16rf];
	}
	return s;
}

doenroll2fa()
{
	if(twofa == nil || twofaslot == nil || random == nil) {
		setsecresult("2FA modules unavailable."); return;
	}
	pass := eget(".content.secpass");
	rec := eget(".content.secrec");
	pin := eget(".content.secpin");
	if(pass == "" || rec == "") {
		setsecresult("Need the secstore password AND a recovery passphrase."); return;
	}
	if(!twofa->available()) {
		setsecresult("Insert your security key first."); return;
	}
	setsecresult("Creating credential — TOUCH your security key now…");
	(cred, ce) := twofa->enroll(pin);
	if(ce != nil) { setsecresult("Enroll failed: " + ce); return; }
	(salt, serr) := newsalt();
	if(salt == nil) { setsecresult("Could not generate a salt: " + serr); return; }
	setsecresult("Binding key — TOUCH again…");
	keys := ("key", cred, tohex2fa(salt)) :: nil;
	err := twofaslot->enroll(getuser2fa(), pass, rec, keys, pin);
	if(err != nil) { setsecresult("Enroll failed: " + err); return; }
	buildpanel(CatSecurity);
	setsecresult("Enrolled. Login now needs this key (or the recovery passphrase).");
}

doaddkey2fa()
{
	if(twofa == nil || twofaslot == nil || random == nil) {
		setsecresult("2FA modules unavailable."); return;
	}
	if(!twofaslot->is2fa(getuser2fa())) {
		setsecresult("Not 2FA yet — use Enroll first."); return;
	}
	pass := eget(".content.secpass");
	rec := eget(".content.secrec");
	pin := eget(".content.secpin");
	if(pass == "" || rec == "") {
		setsecresult("A backup needs the password AND the recovery passphrase."); return;
	}
	if(!twofa->available()) {
		setsecresult("Insert the BACKUP key first."); return;
	}
	setsecresult("Creating backup credential — TOUCH the backup key…");
	(cred, ce) := twofa->enroll(pin);
	if(ce != nil) { setsecresult("Backup failed: " + ce); return; }
	(salt, serr) := newsalt();
	if(salt == nil) { setsecresult("Could not generate a salt: " + serr); return; }
	setsecresult("Binding backup key — TOUCH again…");
	err := twofaslot->addkey(getuser2fa(), pass, rec, cred, tohex2fa(salt), pin);
	if(err != nil) { setsecresult("Backup failed: " + err); return; }
	buildpanel(CatSecurity);
	setsecresult("Backup key added. Either key (+ password) now unlocks login.");
}

dodisable2fa()
{
	if(twofaslot == nil) {
		setsecresult("2FA module unavailable."); return;
	}
	if(!twofaslot->is2fa(getuser2fa())) {
		setsecresult("Account is already password-only."); return;
	}
	pass := eget(".content.secpass");
	rec := eget(".content.secrec");
	pin := eget(".content.secpin");
	if(pass == "") { setsecresult("Need the secstore password."); return; }
	setsecresult("Disabling 2FA — TOUCH your key if it's present…");
	err := twofaslot->disable(getuser2fa(), pass, rec, pin);
	if(err != nil) { setsecresult("Disable failed: " + err); return; }
	buildpanel(CatSecurity);
	setsecresult("2FA disabled. Login is now password-only.");
}



readlines(path: string): array of string
{
	s := readfile(path);
	if(s == nil)
		return nil;
	# Tokenize on newlines
	lines: list of string;
	n := 0;
	while(len s > 0) {
		eol := len s;
		for(i := 0; i < len s; i++) {
			if(s[i] == '\n') {
				eol = i;
				break;
			}
		}
		line := s[0:eol];
		if(eol < len s)
			s = s[eol + 1:];
		else
			s = "";
		line = strip(line);
		if(len line > 0) {
			lines = line :: lines;
			n++;
		}
	}
	if(n == 0)
		return nil;
	result := array[n] of string;
	for(j := n - 1; j >= 0; j--) {
		result[j] = hd lines;
		lines = tl lines;
	}
	return result;
}

# Read space-or-newline separated tokens from a file.
# /tool/_registry returns space-separated on one line.
readtokens(path: string): array of string
{
	s := readfile(path);
	if(s == nil)
		return nil;
	(nil, toks) := sys->tokenize(s, " \t\n");
	if(toks == nil)
		return nil;
	# Count
	n := 0;
	for(t := toks; t != nil; t = tl t)
		n++;
	result := array[n] of string;
	i := 0;
	for(t = toks; t != nil; t = tl t)
		result[i++] = hd t;
	return result;
}

inlist(s: string, arr: array of string): int
{
	if(arr == nil)
		return 0;
	for(i := 0; i < len arr; i++)
		if(arr[i] == s)
			return 1;
	return 0;
}

# ── Actions ───────────────────────────────────────────────────

applytheme(name: string)
{
	# every watching program, desktop or not, follows (lucitheme->watch)
	lt := load Lucitheme Lucitheme->PATH;
	if(lt == nil){
		flashstatus(sys->sprint("error: cannot load %s: %r", Lucitheme->PATH));
		return;
	}
	err := lt->settheme(name);
	if(err != nil){
		flashstatus("error: " + err);
		return;
	}
	flashstatus("theme set to " + name);
}

applytool(name: string, active: int)
{
	cmd: string;
	if(active)
		cmd = "add " + name;
	else
		cmd = "remove " + name;
	writectl("/tool/ctl", cmd);
}

applybudget(name: string, enabled: int)
{
	cmd: string;
	if(enabled)
		cmd = "budget-add " + name;
	else
		cmd = "budget-remove " + name;
	writectl("/tool/ctl", cmd);
}

dobindpath()
{
	path := strip(eget(".content.padd"));
	if(len path == 0)
		return;
	if(writectl("/tool/ctl", "bindpath " + path) >= 0) {
		tk->cmd(top, ".content.padd delete 0 end");
		refreshpaths();
	}
}

dounbindpath()
{
	s := tk->cmd(top, ".content.lb curselection");
	if(s == nil || len s == 0 || s[0] < '0' || s[0] > '9')
		return;
	idx := int s;
	if(path_items == nil || idx < 0 || idx >= len path_items)
		return;
	# Path entries may have " ro"/" rw" suffix — extract just the path
	(path, nil) := str->splitl(path_items[idx], " \t");
	if(path == nil || len path == 0)
		path = path_items[idx];
	if(writectl("/tool/ctl", "unbindpath " + path) >= 0)
		refreshpaths();
}

# Reload the /tool/paths listing into the paths listbox.
refreshpaths()
{
	path_items = readlines("/tool/paths");
	tk->cmd(top, ".content.lb delete 0 end");
	for(i := 0; i < len path_items; i++)
		tk->cmd(top, ".content.lb insert end " + tk->quote(path_items[i]));
	tk->cmd(top, "update");
}

applyllm()
{
	if(llm_is_remote) {
		# Remote mode: dial + mount at /mnt/llm.
		# Always writes auth=keyring + keyfile=/lib/keyring/serve-llm
		# so the boot's mount path takes mount -k (not anonymous
		# mount -A, which hephaestus's default keyring listener hangs
		# up on — INFR-169). If the keyfile isn't on disk yet, the
		# config still saves; the user has to install one via the
		# "Install keyfile from clipboard" button (or push it through
		# devicectl on a phone) before the next launch can authenticate.
		addr := strip(eget(".content.dial"));
		if(len addr == 0) {
			flashstatus("enter a dial address (e.g. tcp!host!5640)");
			return;
		}
		addr = dialnorm->normalize(addr);
		tk->cmd(top, ".content.dial delete 0 end");
		tk->cmd(top, ".content.dial insert end " + tk->quote(addr));
		# Persist only — the actual mount lives in the root
		# namespace established by /lib/sh/profile at boot time, so
		# mounting from this user-space process would not be visible
		# to wm's children (Veltro etc). Tell the user to restart.
		if(!writellmconfig_full("remote", "", "", "", addr,
			"keyring", Keyringinst->DEFAULT_PATH))
			return;
		if(keyring_present())
			flashstatus("LLM dial + keyring saved — close InferNode and relaunch");
		else
			flashstatus("LLM dial saved — install keyfile, then relaunch");
		return;
	}

	# Local mode: determine selected backend
	backend := tkv("llmbackend");
	if(backend != "api" && backend != "openai" && !iscligateway(backend))
		backend = "api";

	url := strip(eget(".content.url"));
	model := strip(eget(".content.model"));

	# CLI gateways: hand off to llmctl ("set claude" / "set codex" starts
	# the gate, stops the GPU stacks, waits for health, writes url= and
	# the backend into ndb) when the /llm synthfs is mounted. Without the
	# synthfs (no llmctl9p on this host) persist config only — the user
	# starts the gate by hand (tools/claude-gate, tools/codex-gate).
	if(iscligateway(backend)) {
		(gatename, gatedir, gateverb) := gateinfo(backend);
		if(llm_have_synthfs) {
			flashstatus("starting " + gatename + "…");
			err := writellmctl(gateverb);
			if(err != "") {
				flashstatus("llmctl error: " + err);
				return;
			}
			if(!writellmconfig("local", backend, url, model, ""))
				return;
			flashstatus(gatelabel(backend) +
				" gateway active — restart llmsrv for the new URL to be dialed");
			return;
		}
		if(!writellmconfig("local", backend, url, model, ""))
			return;
		flashstatus("saved — start " + gatename + " on the host (" + gatedir +
			"), then relaunch");
		return;
	}

	# If the user picked Ollama or SGLang via the stack radio (only
	# offered when backend=openai and /llm/ctl is mounted), hand off
	# to llmctl via the synthetic FS — it stops the other backend,
	# starts the chosen one, waits for health, and updates ndb. We
	# still call writellmconfig afterwards to capture the user's
	# `model=` choice (llmctl only touches `url=`).
	if(backend == "openai" && llm_have_synthfs) {
		stack := tkv("llmstack");
		if(stack != "" && stack != "custom") {
			flashstatus(sys->sprint(
				"switching to %s (may take up to 60s for cold sglang start)…",
				stack));
			err := writellmctl("set " + stack);
			if(err != "") {
				flashstatus("llmctl error: " + err);
				return;
			}
			# llmctl wrote `url=` for us; preserve model and reload.
			if(!writellmconfig("local", backend, url, model, ""))
				return;
			flashstatus(sys->sprint(
				"switched to %s — restart llmsrv for the new URL to be dialed",
				stack));
			return;
		}
	}

	if(!writellmconfig("local", backend, url, model, ""))
		return;
	flashstatus("LLM config saved — restart llmsrv for backend/URL changes");
}

# True when the URL is empty or is itself just some backend's default —
# i.e. safe to replace when the user switches the backend radio. A
# hand-entered URL never matches and is preserved.
isdefaulturl(u: string): int
{
	u = strip(u);
	return u == "" ||
		u == "https://api.anthropic.com" ||
		u == "http://localhost:11434/v1" ||
		u == "http://127.0.0.1:11434/v1" ||
		u == "http://127.0.0.1:30000/v1" ||
		u == "http://127.0.0.1:11435/v1" ||
		u == "http://127.0.0.1:11436/v1";
}

# The backends that are a host-side CLI gateway rather than a model server.
iscligateway(backend: string): int
{
	return backend == "cli" || backend == "codex";
}

# (daemon name, checkout dir, llmctl verb) for a CLI-gateway backend.
gateinfo(backend: string): (string, string, string)
{
	if(backend == "codex")
		return ("codex-gate", "tools/codex-gate", "set codex");
	return ("claude-gate", "tools/claude-gate", "set claude");
}

gatelabel(backend: string): string
{
	if(backend == "codex")
		return "Codex CLI";
	return "Claude CLI";
}

defaulturlfor(backend: string): string
{
	case backend {
	"openai" =>	return "http://localhost:11434/v1";
	"api" =>	return "https://api.anthropic.com";
	"cli" =>	return "http://127.0.0.1:11435/v1";
	"codex" =>	return "http://127.0.0.1:11436/v1";
	}
	return "";
}

readllmconfig(): (string, string, string, string, string, int)
{
	# Returns (mode, backend, url, model, dial, haskey).
	# Fallbacks are intentionally blank: a fresh install ships
	# /lib/ndb/llm with no backend or model set, and the Settings UI
	# is the user's first opportunity to pick. Pre-populating a model
	# string (especially one from a different backend than the user
	# is about to choose) is the wrong default.
	mode := "local";
	backend := "";
	url := "";
	model := "";
	dial := "";
	haskey := 0;

	lines := readlines("/lib/ndb/llm");
	if(lines != nil) {
		for(i := 0; i < len lines; i++) {
			line := lines[i];
			if(len line > 5 && line[0:5] == "mode=")
				mode = line[5:];
			else if(len line > 8 && line[0:8] == "backend=")
				backend = line[8:];
			else if(len line > 4 && line[0:4] == "url=")
				url = line[4:];
			else if(len line > 6 && line[0:6] == "model=")
				model = line[6:];
			else if(len line > 5 && line[0:5] == "dial=")
				dial = line[5:];
		}
	}

	# Set a default URL ONLY when the user has already chosen a backend
	# but the URL field is empty. If backend is also blank (fresh install),
	# leave URL blank too - the user picks both.
	if(url == "" && backend != "") {
		if(backend == "openai")
			url = "http://localhost:11434/v1";
		else if(backend == "api")
			url = "https://api.anthropic.com";
		else if(backend == "cli")
			url = "http://127.0.0.1:11435/v1";
		else if(backend == "codex")
			url = "http://127.0.0.1:11436/v1";
	}

	# Check for API key in factotum
	content := tread("/mnt/factotum/ctl", Waitfile);
	if(hassubstr(content, "anthropic") || hassubstr(content, "llm"))
		haskey = 1;

	return (mode, backend, url, model, dial, haskey);
}

# The connected backend's model catalogue, read from /mnt/llm/models
# (served by llmsrv). nil when the file is absent/empty — no llmsrv
# mounted, the backend is unreachable or slow, or it lists nothing.
readllmmodels(): array of string
{
	return readlines("/mnt/llm/models");
}

# Write the configuration; 0 if it could not be, said in the status line
writellmconfig(mode, backend, url, model, dial: string): int
{
	return writellmconfig_full(mode, backend, url, model, dial, "", "");
}

# Extended form that also writes auth=/keyfile= when those are set.
# Pass auth="" + keyfile="" to leave any existing entries untouched
# (matches the old single-arg writellmconfig behaviour). Pass
# non-empty values to overwrite them — Remote 9P (INFR-169) takes
# auth="keyring" + keyfile=Keyringinst->DEFAULT_PATH so the boot path uses
# mount -k instead of falling through to anonymous mount -A.
writellmconfig_full(mode, backend, url, model, dial, auth, keyfile: string): int
{
	# Preserve unknown keys we don't manage; auth=/keyfile= are
	# rewritten only when the caller passes a value.
	extra := "";
	existing := readlines("/lib/ndb/llm");
	for(i := 0; i < len existing; i++) {
		line := existing[i];
		if(islinekey(line, "mode") || islinekey(line, "backend") ||
		   islinekey(line, "url") || islinekey(line, "model") ||
		   islinekey(line, "dial"))
			continue;
		if(auth != "" && islinekey(line, "auth"))
			continue;
		if(keyfile != "" && islinekey(line, "keyfile"))
			continue;
		extra += line + "\n";
	}

	fd := sys->create("/lib/ndb/llm", Sys->OWRITE, 8r666);
	if(fd == nil) {
		flashstatus(sys->sprint("cannot write config: %r"));
		return 0;
	}
	config := sys->sprint("mode=%s\nbackend=%s\nurl=%s\nmodel=%s\ndial=%s\n",
		mode, backend, url, model, dial);
	if(auth != "")
		config += "auth=" + auth + "\n";
	if(keyfile != "")
		config += "keyfile=" + keyfile + "\n";
	config += extra;
	b := array of byte config;
	if(sys->write(fd, b, len b) != len b) {
		flashstatus(sys->sprint("cannot write config: %r"));
		return 0;
	}
	return 1;
}

# Keyring helpers (INFR-169) — thin shims around keyringinst so the
# install path can be unit-tested without dragging in wmclient or
# the Settings UI. See appl/lib/keyringinst.b and
# tests/keyringinst_test.b.
keyring_present(): int
{
	return keyringinst->present();
}

keyring_status_text(): string
{
	return keyringinst->status_text();
}

# Snarf → prepare_payload → install_payload. Settings owns the UI
# (snarf read + flashstatus); keyringinst owns the file write so we
# can exercise it from a test that targets /tmp.
install_keyring_from_snarf()
{
	buf := snarfget();
	if(buf == nil || len buf == 0) {
		flashstatus("clipboard is empty — copy the serve-llm keyfile first");
		return;
	}
	payload := keyringinst->prepare_payload(buf);
	err := keyringinst->install_payload(payload, Keyringinst->DEFAULT_PATH);
	if(err != nil) {
		flashstatus(err);
		return;
	}
	flashstatus(sys->sprint("keyfile installed (%d bytes) at %s",
		len payload, Keyringinst->DEFAULT_PATH));
}

# Snarf → prepare_payload → bioauth->store. The slot name "serve-llm"
# is what boot.sh asks for via /phone/bio_retrieve before falling back
# to the plaintext file. Triggers the OS biometric prompt on the
# device — caller blocks here until the user authenticates.
install_keyring_to_biometric()
{
	if(bioauth == nil) {
		flashstatus("biometric: module not loaded");
		return;
	}
	buf := snarfget();
	if(buf == nil || len buf == 0) {
		flashstatus("clipboard is empty — copy the serve-llm keyfile first");
		return;
	}
	payload := keyringinst->prepare_payload(buf);
	err := bioauth->store("serve-llm", payload);
	if(err != nil) {
		flashstatus(err);
		return;
	}
	flashstatus(sys->sprint("keyfile sealed in biometric store (%d bytes, slot serve-llm)",
		len payload));
}

islinekey(line, key: string): int
{
	klen := len key + 1;
	return len line >= klen && line[0:klen] == key + "=";
}

# ── /llm synthetic FS (served by llmctl9p) ────────────────────
# Settings reads /llm/status for live state and writes verbs to
# /llm/ctl. The daemon owns the actual systemctl + ndb work; this
# file does uniform file I/O only — no shell exec, no special-case
# logic for "which backend is up". When the daemon isn't mounted we
# fall back to the legacy URL-only path.

synthfs_present(): int
{
	return texists("/llm/ctl");
}

readllmstatus_raw(): string
{
	return tread("/llm/status", Waitfile);
}

# Single-line status summary for the panel label. Reduces the daemon's
# verbose multi-line output to "backend / healthy / url".
readllmstatus_summary(): string
{
	raw := readllmstatus_raw();
	if(raw == "")
		return "Stack status: (llmctl9p daemon not responding)";
	backend := pickfield(raw, "backend");
	healthy := pickfield(raw, "healthy");
	return sys->sprint("Stack status: active=%s healthy=%s", backend, healthy);
}

# `key  value` (two-space delimited per the daemon's format). Returns
# the value or "" if the field is absent.
pickfield(raw, key: string): string
{
	(lines, nil) := splitlines(raw);
	for(i := 0; i < len lines; i++) {
		line := lines[i];
		if(len line > len key && line[0:len key] == key) {
			rest := line[len key:];
			while(len rest > 0 && (rest[0] == ' ' || rest[0] == '\t'))
				rest = rest[1:];
			return rest;
		}
	}
	return "";
}

splitlines(s: string): (array of string, string)
{
	# Walk once to count, again to fill. Trailing newline is dropped.
	n := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			n++;
	if(len s > 0 && s[len s - 1] != '\n')
		n++;
	out := array[n] of string;
	last := 0; k := 0;
	for(i = 0; i < len s; i++) {
		if(s[i] == '\n') {
			out[k++] = s[last:i];
			last = i + 1;
		}
	}
	if(last < len s)
		out[k++] = s[last:];
	return (out, nil);
}

# Map current /llm/status "backend" value to a llm_stack_names index.
# Anything that isn't ollama/sglang collapses to "custom" so an
# externally-managed setup doesn't surprise the radio.
llm_stack_index_from_status(): int
{
	b := pickfield(readllmstatus_raw(), "backend");
	for(i := 0; i < len llm_stack_names; i++)
		if(llm_stack_names[i] == b)
			return i;
	return len llm_stack_names - 1;	# "custom"
}

# Write a verb to /llm/ctl. Returns "" on success, a human-readable
# error string on failure. The daemon validates the verb and shells
# out to host llmctl; that synchronous host call may take ~60s on a
# cold sglang start (flashinfer JIT compile).
writellmctl(verb: string): string
{
	if((e := twrite("/llm/ctl", verb, Waitllmctl)) != nil)
		return "/llm/ctl: " + e;
	return "";
}

# Is a key added now saved?  factotum's secstore file says (factotum(4)):
# a file in /tmp was asked, which anything could make and which stayed
# from boot to boot.
secstoreunlocked(): int
{
	s := tread("/mnt/factotum/secstore", Waitfile);
	return len s >= 6 && s[0:6] == "saving";
}

# 32 random bytes for a second factor's salt, or nil and why.  randombuf
# raises when the generator has nothing to give (it returned zeros,
# and a salt of zeros was used); the exception ended the panel's thread.
newsalt(): (array of byte, string)
{
	{
		salt := random->randombuf(Random->ReallyRandom, 32);
		if(salt == nil || len salt != 32)
			return (nil, "the random number generator gave nothing");
		return (salt, nil);
	} exception e {
	"random:*" =>
		return (nil, e);
	}
}

hassubstr(s, sub: string): int
{
	slen := len s;
	sublen := len sub;
	if(sublen > slen)
		return 0;
	for(i := 0; i <= slen - sublen; i++) {
		if(s[i:i+sublen] == sub)
			return 1;
	}
	return 0;
}

# Read the live source registry from /mnt/msg/status (best-effort display).
readmsgstatus(): string
{
	if(!texists("/mnt/msg/status"))
		return "(msg9p not mounted at /mnt/msg)";
	s := tread("/mnt/msg/status", Waitfile);
	if(s == nil)
		return "(no sources registered)";
	return s;
}

# Register the email source live from /lib/veltro/sources/email.conf — the same
# line boot replays at startup. Credentials come from the keyring Email Account;
# a missing-creds register fails softly and is reported in the status bar.
doregisteremail()
{
	cfd := sys->open("/lib/veltro/sources/email.conf", Sys->OREAD);
	if(cfd == nil) {
		flashstatus("no email.conf — use Edit Email Account first");
		return;
	}
	cfd = nil;
	# on one line, as boot gives it: msg9p takes a command's first line,
	# and the settings after it were dropped
	conf := "";
	(nil, w) := sys->tokenize(readfile("/lib/veltro/sources/email.conf"), " \t\r\n");
	for(; w != nil; w = tl w)
		conf += " " + hd w;
	if(conf == "") {
		flashstatus("email.conf is empty");
		return;
	}

	cmd := "register email /dis/veltro/sources/email.dis" + conf;
	if((e := twrite("/mnt/msg/ctl", cmd, Waitctl)) != nil)
		flashstatus("register failed: " + e);
	else
		flashstatus("email source registered");

	# Refresh the live registry display.
	if(category == CatMessaging)
		buildpanel(CatMessaging);
}

# Open a text file for the user to edit: every button of Settings that
# opens a file comes here.  The file is plumbed, and the plumbing rules
# say where it goes: on the Desktop (lib/wm/plumbing) a Xenith window
# under wm/wm, in Lucifer (lib/lucifer/plumbing) the presentation zone,
# whose plumb handler (lucipres) gives text to its editor.  Settings has
# no say in which editor, and does not know which interface it is in.
# With no plumber it starts an editor itself: in Lucifer's zone when
# there is one (an app there cannot open a window of its own), else in a
# window.  A file that may not exist yet (a configuration Settings asks
# the user to write) is made, empty, when create is set.
openineditor(path: string, create: int)
{
	(ok, nil) := sys->stat(path);
	if(ok < 0 && create)
		ok = mkfile(path);
	if(ok < 0) {
		flashstatus(path + " not accessible — check namespace paths");
		sys->fprint(stderr, "settings: stat %s failed: %r\n", path);
		return;
	}

	if(plumbfile(path) || presentationopen(path) || windowopen(path))
		flashstatus("opened " + path);
	else
		flashstatus("cannot open an editor for " + path);
}

# Make path, empty, and the directories it needs; 0 if it is there after.
mkfile(path: string): int
{
	for(i := 1; i < len path; i++)
		if(path[i] == '/' && sys->stat(path[0:i]).t0 < 0)
			sys->create(path[0:i], Sys->OREAD, Sys->DMDIR|8r755);
	fd := sys->create(path, Sys->OWRITE|Sys->OEXCL, 8r644);
	if(fd == nil && sys->stat(path).t0 < 0)
		return -1;
	return 0;
}

# Send the file's name to the plumber; 0 if there is none or nothing
# takes it.  The plumber is looked for each time: it may have started
# after Settings did.
plumbfile(path: string): int
{
	if(plumbmsg == nil) {
		plumbmsg = load Plumbmsg Plumbmsg->PATH;
		if(plumbmsg == nil)
			return 0;
	}
	if(plumbmsg->init(1, nil, 0) < 0)
		return 0;
	msg := ref Msg("Settings", "", "/", "text", "", array of byte path);
	return msg.send() >= 0;
}

# Lucifer with no plumber: an editor of the file's own in the
# presentation zone.  Which editor a file goes to is the plumb handler's
# policy (lucipres), not repeated here.
editseq := 0;

presentationopen(path: string): int
{
	actid := readfile("/mnt/ui/activity/current");
	if(actid == nil)
		return 0;
	pctl := sys->sprint("/mnt/ui/activity/%s/presentation/ctl", strip(actid));
	id := sys->sprint("settings-edit-%d", ++editseq);
	cmd := sys->sprint("create id=%s type=app dis=/dis/wm/editor.dis label=editor data=%s", id, path);
	if(writectl(pctl, cmd) < 0)
		return 0;
	writectl(pctl, "center id=" + id);
	return 1;
}

# No plumber and no Lucifer: wm/editor in a window of its own, on our
# draw context (wm/wm's, under the Desktop).
windowopen(path: string): int
{
	if(ctxt_g == nil)
		return 0;
	ed := load Runnable "/dis/wm/editor.dis";
	if(ed == nil) {
		sys->fprint(stderr, "settings: cannot load /dis/wm/editor.dis: %r\n");
		return 0;
	}
	spawn runeditor(ed, path);
	return 1;
}

runeditor(ed: Runnable, path: string)
{
	# a group of its own: Settings' Exit must not take the editor with it
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);
	ed->init(ctxt_g, "editor" :: path :: nil);
}

# ── Theme listener ─────────────────────────────────────────────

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
		c_dim = col(th.dim >> 8);
		c_accent = col(th.accent >> 8);
		c_border = col(th.border >> 8);	# a line, not the editor's line numbers
		c_selbg = col(th.selbg >> 8);
		c_seltext = col(th.seltext >> 8);
	} else {
		c_bg = col(16r080808);
		c_fg = col(16rcccccc);
		c_dim = col(16r999999);
		c_accent = col(16re8553a);
		c_border = col(16r242424);
		c_selbg = col(16re8553a);
		c_seltext = col(16r080808);
	}
}

reloadcolors()
{
	loadcolors();
	if(top == nil)
		return;
	tkclient->wmctl(top, "retheme");
	cat := category;
	tk->cmd(top, ".cv delete all");
	tk->cmd(top, "destroy .cats");
	tk->cmd(top, "destroy .content");
	tk->cmd(top, "destroy .status");
	tk->cmd(top, "destroy .back .sb .cv");
	category = cat;
	buildui();
}

# ── Helpers ───────────────────────────────────────────────────

writectl(path, cmd: string): int
{
	if((e := twrite(path, cmd, Waitctl)) != nil) {
		flashstatus("error: " + e);
		return -1;
	}
	return len cmd;
}

# the radio's chip id as ifc's ifstats gives it ("0x4345", "0xa9a6"), or nil
wifichip(ifc: string): string
{
	(nil, ws) := sys->tokenize(readfile(ifc + "/ifstats"), " \t\n");
	for(; ws != nil && tl ws != nil; ws = tl ws)
		if(hd ws == "chip:")
			return hd tl ws;
	return nil;
}

readfile(path: string): string
{
	return tread(path, Waitfile);
}

strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

snarfget(): string
{
	fd := sys->open("/chan/snarf", Sys->OREAD);
	if(fd == nil)
		return "";
	s := "";
	buf := array[4096] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	for(;;){
		n := sys->read(fd, buf[cut:], len buf - cut);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, cut + n);
		s += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	return s;
}
flashstatus(msg: string)
{
	if(top != nil){
		tk->cmd(top, ".status configure -text " + tk->quote(msg));
		tk->cmd(top, "update");
	}
}


# ── Updates panel ──────────────────────────────────────────────
# Releases of the system as they are published: dist(8).  The panel has
# nothing of its own: it shows what /lib/sh/dist's status says, which has the
# watcher's word in it, pauses and resumes with the same script, and gives
# a code to /lib/sh/enrol.  They run in procs of their own, which report on
# updch.

updch: chan of (int, string, string);	# which panel it was for, what was run, what it said
updgen := 0;		# this panel: an answer for an earlier one is not shown
updbusy := 0;		# enrol is at work
updstrictbusy := 0;	# strict mode is being changed
updstrictsaid := "";	# and what became of that
updsaid := "";		# what became of the last thing asked for

# the state directory, as the login profile names it (on a host, from its device)
upddir(): string
{
	env := load Env Env->PATH;
	if(env != nil){
		l := str->unquoted(env->getenv("distdir"));
		if(l != nil && hd l != "")
			return hd l;
	}
	return "/usr/inferno/dist";
}

panelupdates()
{
	updgen++;
	d := upddir();
	asked := texists(d + "/on") && texists(d + "/from");
	paused := texists(d + "/paused");
	if(!asked)
		hdr("updh", "This machine is not set up for updates");
	else {
		if(paused)
			hdr("updh", "Updates are paused");
		else
			hdr("updh", "Updates are on");
		lbl("updstat", "...");
		spawn runsh(updgen, "status", "sh" :: "/lib/sh/dist" :: d :: "status" :: nil);
		if(paused)
			btn("updres", "Resume updates", "updresume");
		else
			btn("updpau", "Pause updates", "updpause");
		updstrictpanel(texists(d + "/unsigned"));
	}
	if(asked)
		hdr("updch", "A new code for this machine");
	else
		hdr("updch", "If you were given a code");
	lbl("updhint", "Paste the line you were sent, or type it here.");
	entryrow("updcode", "");
	tk->cmd(top, "bind .content.updcode <Key-\n> {send act updenrol}");
	tkcmds(array[] of {
		"frame .content.updb -background " + c_bg,
		"button .content.updb.p -text Paste -command {send act updpaste}",
		"button .content.updb.s -text {Set up} -command {send act updenrol}",
		"pack .content.updb.p .content.updb.s -side left -padx 2",
		"pack .content.updb -side top -anchor w -pady 3",
	});
	lbl("updres1", updfold(updsaid));
	updsaid = "";
}

updpaste()
{
	s := strip(snarfget());
	tk->cmd(top, ".content.updcode delete 0 end");
	tk->cmd(top, ".content.updcode insert end " + tk->quote(s));
}

# the line as it was mailed, or the address and the code: its last two words
updenrol(s: string)
{
	if(updbusy)
		return;
	(n, l) := sys->tokenize(s, " \t\r\n");
	if(n < 2){
		setpanellbl("updres1", "That is not all of it: the address is needed, then the code.");
		return;
	}
	for(; tl tl l != nil; l = tl l)
		;
	updbusy = 1;
	setpanellbl("updres1", "Asking the server...");
	spawn runsh(updgen, "enrol", "sh" :: "/lib/sh/enrol" :: l);
}

# Strict mode: modules are loaded only if signed (sign(3)).  The keys are set,
# and locked, as InferNode starts (distboot), so a change here is for the next start.
# Less protection is asked for with what the user logs in with.
# ── Trusted developers ─────────────────────────────────────────
# Whose programs run in strict mode besides InferNode's (developers.m): one
# is looked up first, a key file or a name that is there, and shown; then the
# owner's password does it.

devadd, devremove, devwho, devsum, devsaid: string;

devforget()
{
	devadd = devremove = devwho = devsum = devsaid = "";
}

developers(): Developers
{
	d := load Developers Developers->PATH;
	if(d != nil)
		d->init();
	return d;
}

paneldevelopers()
{
	updgen++;
	hdr("devh", "Developers whose programs you trust");
	d := developers();
	if(d == nil){
		lbl("devres", sys->sprint("This cannot be shown: %r"));
		return;
	}
	if(devwho != ""){
		if(devadd != ""){
			lbl("devq", updfold("Trust " + devwho + "? Every program they sign will run here, and can do what InferNode's own can. They cannot send you updates."));
			lbl("devs", "Ask them for this, by another way than the key came:\n" + devsum[0:48] + "\n" + devsum[48:]);
		}else
			lbl("devq", updfold("Stop trusting " + devwho + "? Programs they signed will not run in strict mode."));
		lbl("devres", updfold(devsaid));
		devsaid = "";
		secentry("devpass", "password");
		if(twofaslot != nil && twofaslot->is2fa(getuser2fa()))
			secentry("devpin", "YubiKey PIN (blank if it has none), then touch the key");
		verb := "Trust " + devwho;
		if(devadd == "")
			verb = "Stop trusting " + devwho;
		tkcmds(array[] of {
			"frame .content.devb -background " + c_bg,
			"button .content.devb.y -text " + tk->quote(verb) + " -command {send act devdo}",
			"button .content.devb.n -text Back -command {send act devback}",
			"pack .content.devb.y .content.devb.n -side left -padx 2",
			"pack .content.devb -side top -anchor w -pady 3",
		});
		return;
	}
	l := d->names(upddir());
	s := "";
	for(; l != nil; l = tl l){
		(w, h) := hd l;
		if(len h > 16)
			h = h[0:16];
		s = w + "  " + h + "...\n" + s;
	}
	if(s == "")
		s = "None. In strict mode only InferNode's own programs run.";
	else
		s = s[0:len s - 1];
	lbl("devl", s);
	lbl("devhint", updfold("To add one, the file with their public key. To remove one, their name."));
	entryrow("devwhat", "");
	tk->cmd(top, "bind .content.devwhat <Key-\n> {send act devlook}");
	btn("devlook", "Look it up", "devlook");
	lbl("devres", updfold(devsaid));
	devsaid = "";
}

devlook(what: string)
{
	what = strip(what);
	devforget();
	d := developers();
	if(d == nil || what == "")
		return;
	for(l := d->names(upddir()); l != nil; l = tl l)
		if((hd l).t0 == what)
			(devremove, devwho) = (what, what);
	if(devremove == ""){
		b := array[16384] of byte;
		fd := sys->open(what, Sys->OREAD);
		n := -1;
		if(fd != nil)
			n = sys->readn(fd, b, len b);
		if(n < 0)
			devsaid = sys->sprint("There is no developer of that name, and no such file can be read: %r");
		else {
			(line, who, sum, err) := d->parse(string b[0:n]);
			if(err != nil)
				devsaid = "Not added: " + err + ".";
			else
				(devadd, devwho, devsum) = (line, who, sum);
		}
	}
	buildpanel(CatDevelopers);
}

devdo(pass, pin: string)
{
	if(updstrictbusy || devwho == "")
		return;
	if(pass == ""){
		setpanellbl("devres", "Your password is needed.");
		return;
	}
	updstrictbusy = 1;
	setpanellbl("devres", "Checking...");
	tk->cmd(top, ".content.devpass delete 0 end");
	tk->cmd(top, ".content.devpin delete 0 end");
	spawn devproc(updgen, devadd, devremove, devwho, pass, pin);
}

devproc(gen: int, add, remove, who, pass, pin: string)
{
	d := developers();
	err := sys->sprint("%r");
	if(d != nil)
		err = d->change(upddir(), Twofaslot->Addr, getuser2fa(), pass, pin, add, remove);
	if(err != nil)
		updch <-= (gen, "developer", "-Nothing was changed: " + err);
	else if(add != "")
		updch <-= (gen, "developer", "+" + who + "'s programs will run the next time InferNode starts, once you have logged in.");
	else
		updch <-= (gen, "developer", "+" + who + "'s programs will not run from the next time InferNode starts.");
}

updstrictpanel(off: int)
{
	hdr("updsh", "Strict mode");
	lbl("updsnow", "...");
	if(off){
		btn("updson", "Turn on strict mode", "updstricton");
		lbl("updsres", updfold(updstrictsaid));
		updstrictsaid = "";
		return;
	}
	lbl("updswhy", updfold("With it off, any program can run, even one you were tricked into getting."));
	lbl("updsres", updfold(updstrictsaid));	# here: below the button it can be out of sight
	updstrictsaid = "";
	secentry("updspass", "password");
	if(twofaslot != nil && twofaslot->is2fa(getuser2fa()))
		secentry("updspin", "YubiKey PIN (blank if it has none), then touch the key");
	btn("updsoff", "Turn off strict mode", "updstrictoff");
}

updstrict(on: int, pass, pin: string)
{
	if(updstrictbusy)
		return;
	if(!on && pass == ""){
		setpanellbl("updsres", "Your password is needed to turn it off.");
		return;
	}
	updstrictbusy = 1;
	if(!on){
		setpanellbl("updsres", "Checking...");
		tk->cmd(top, ".content.updspass delete 0 end");
		tk->cmd(top, ".content.updspin delete 0 end");
	}
	spawn updstrictproc(updgen, on, pass, pin);
}

updstrictproc(gen, on: int, pass, pin: string)
{
	if(!on && (err := isowner(pass, pin)) != nil){
		updch <-= (gen, "strictoff", "-" + err);
		return;
	}
	(op, what) := ("strictoff", "off");
	if(on)
		(op, what) = ("stricton", "on");
	runsh(gen, op, "sh" :: "/lib/sh/dist" :: upddir() :: "strict" :: what :: nil);
}

# nil if this is the password of the account, and its second factor is here, if it has one
isowner(pass, pin: string): string
{
	secstore := load Secstore Secstore->PATH;
	if(secstore == nil)
		return sys->sprint("cannot load secstore: %r");
	secstore->init();
	user := getuser2fa();
	c := secstore->mkcreds(user, pass);
	if(c == nil)
		return "the password could not be checked";
	err: string;
	{
		(conn, srv, diag) := secstore->connect6(Twofaslot->Addr, c);
		if(conn == nil || srv == nil){
			err = "the password was not accepted";
			if(diag != nil)
				err += " (" + diag + ")";
		}
		conn = nil;
		if(err == nil && twofaslot != nil && twofaslot->is2fa(user)){
			(dk, e) := twofaslot->unlock(user, c, "", pin);
			if(dk == nil)
				err = "the YubiKey was not accepted: " + e;
			for(i := 0; i < len dk; i++)
				dk[i] = byte 0;
		}
	} exception e {
	"*" =>
		err = "the password could not be checked: " + e;
	}
	secstore->erasecreds(c);
	return err;
}

updpause(on: int)
{
	op := "resume";
	if(on)
		op = "pause";
	spawn runsh(updgen, op, "sh" :: "/lib/sh/dist" :: upddir() :: op :: nil);
}

# lines short enough for the panel (wrap does it for a phone)
updfold(s: string): string
{
	if(mobile)
		return s;
	out := "";
	w := 0;
	(nil, l) := sys->tokenize(s, " ");
	for(; l != nil; l = tl l){
		if(w > 0 && w + len hd l > 52){
			out += "\n";
			w = 0;
		}
		if(w > 0)
			out += " ";
		out += hd l;
		w += len hd l + 1;
	}
	return out;
}

# A script, and what it said on either output; said begins with + if it worked.
# One that does not end is ended, a watcher that never answers being one:
# what it had said is shown.
runsh(gen: int, what: string, args: list of string)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		updch <-= (gen, what, sys->sprint("-%r"));
		return;
	}
	done := chan[1] of string;
	pidc := chan of int;
	spawn shproc(pidc, p[1], args, done);
	pid := <-pidc;
	p[1] = nil;
	ms := 20000;
	if(what == "enrol")
		ms = 180000;
	stop := chan[1] of int;
	spawn shlimit(pid, ms, stop);
	out := "";
	buf := array[1024] of byte;
	while((n := sys->read(p[0], buf, len buf)) > 0)
		if(len out < 8192)
			out += string buf[0:n];
	stop <-= 1;
	tmo := chan[1] of int;
	spawn after(tmo, 2000);
	e := "stopped";
	alt {
	e = <-done =>
		;
	<-tmo =>
		;
	}
	if(e == nil)
		updch <-= (gen, what, "+" + out);
	else
		updch <-= (gen, what, "-" + out);
}

shlimit(pid, ms: int, stop: chan of int)
{
	tmo := chan[1] of int;
	spawn after(tmo, ms);
	alt {
	<-stop =>
		;
	<-tmo =>
		fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "killgrp");
	}
}

shproc(pidc: chan of int, fd: ref Sys->FD, args: list of string, done: chan of string)
{
	pidc <-= sys->pctl(Sys->FORKFD|Sys->FORKNS|Sys->FORKENV|Sys->NEWPGRP, nil);
	nfd := sys->open("/dev/null", Sys->OREAD);
	if(nfd != nil)
		sys->dup(nfd.fd, 0);
	sys->dup(fd.fd, 1);
	sys->dup(fd.fd, 2);
	fd = nfd = nil;
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	sh := load Runnable "/dis/sh.dis";
	if(sh == nil){
		sys->print("cannot load sh: %r\n");
		done <-= "fail";
		return;
	}
	{
		sh->init(nil, args);
	} exception e {
	"*" =>
		done <-= e;
		return;
	}
	done <-= nil;
}

updresult(gen: int, what, said: string)
{
	ok := said != "" && said[0] == '+';
	if(said != "")
		said = said[1:];
	if(what == "pause" || what == "resume"){
		if(!ok)
			updsaid = "That could not be done: " + strip(said);
		else if(what == "pause")
			updsaid = "No new release will be installed until you resume.";
		else
			updsaid = "Anything published while paused will be installed in a minute or two.";
		if(category == CatUpdates)
			buildpanel(CatUpdates);
		return;
	}
	if(what == "developer"){
		updstrictbusy = 0;
		if(ok)
			devforget();
		devsaid = strip(said);
		if(category == CatDevelopers)
			buildpanel(CatDevelopers);
		return;
	}
	if(what == "stricton" || what == "strictoff"){
		updstrictbusy = 0;
		if(!ok)
			updstrictsaid = "Nothing was changed: " + strip(said);
		else if(what == "stricton")
			updstrictsaid = "Strict mode will be on the next time InferNode starts.";
		else
			updstrictsaid = "Strict mode will be off the next time InferNode starts. Until then it is as it was.";
		if(category == CatUpdates)
			buildpanel(CatUpdates);
		return;
	}
	if(what == "enrol"){
		updbusy = 0;
		(nil, l) := sys->tokenize(said, "\n");
		said = "";
		for(; l != nil; l = tl l)
			said = hd l;
		if(len said > 7 && said[0:7] == "enrol: ")
			said = said[7:];
		if(len said > 200)
			said = said[0:200] + "...";
		if(ok)
			updsaid = "Set up. Updates begin the next time InferNode starts.";
		else
			updsaid = "Not set up: " + said;
		if(category != CatUpdates)
			return;
		if(ok)
			buildpanel(CatUpdates);
		else {
			setpanellbl("updres1", updfold(updsaid));
			updsaid = "";
		}
		return;
	}
	if(category == CatUpdates && gen == updgen){
		setpanellbl("updstat", updwords(said));
		setpanellbl("updsnow", updfold(strictwords(said)));
	}
}

# dist's status (dist(8)) in sentences
strictwords(s: string): string
{
	for((nil, l) := sys->tokenize(s, "\n"); l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n < 3 || hd f != "strict")
			continue;
		now := hd tl f;
		next := hd tl tl f;
		if(now == "on" && next == "on")
			return "Strict mode is on.";
		if(now == "on")
			return "Strict mode is on, and will be off from the next start.";
		if(next == "off")
			return "Strict mode is off: InferNode runs programs whoever made them.";
		if(n > 3)
			return "Strict mode is not on yet: the release that runs has no signed programs. It comes on with the first that has.";
		return "Strict mode is off now, and will be on from the next start.";
	}
	return "It is not known whether strict mode is on.";
}

updwords(s: string): string
{
	out := "";
	runs := "";
	conn := "Updates begin the next time InferNode starts.";
	last := "";
	keys := "";
	for((nil, l) := sys->tokenize(s, "\n"); l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n < 2)
			continue;
		case hd f {
		"running" =>
			if(n >= 3 && hd tl f != "the" && hd tl tl f != "shipped"){
				runs = hd tl tl f;
				out = "Running release " + runs + ".\n" + out;
			}else
				out = "Running the release InferNode came with.\n" + out;
		"new" =>
			if(n >= 3 && hd tl tl f != runs)
				out += "Release " + hd tl tl f + " is installed and will run from the next start.\n";
		"bad" =>
			out += "Release " + hd tl f + " did not start properly and was not kept.\n";
		"watcher" =>
			if(hd tl f == "connected")
				conn = "Connected to the update server.";
			else
				conn = "Not connected to the update server. It will try again by itself.";
		"said" =>
			last = (hd l)[len "said ":];
			pre := "distwatch: ";
			if(len last > len pre && last[0:len pre] == pre)
				last = last[len pre:];
			if(len last > 160)
				last = last[0:160] + "...";
		"signed" =>
			# signed by key date: a server that keeps releases back
			# shows here; a recovery key signs once in years
			if(n >= 4 && !(len hd tl tl f >= 8 && (hd tl tl f)[0:8] == "recovery")){
				keys += hd tl tl f + " last signed";
				for(f = tl tl tl f; f != nil; f = tl f)
					keys += " " + hd f;
				keys += ".\n";
			}
		}
	}
	out += updfold(conn) + "\n";
	if(last != "")
		out += updfold("It last said: " + last) + "\n";
	return strip(out + keys);
}

# ── Network panel ──────────────────────────────────────────────
# Wi-Fi through wifi(1) (status, scan, join, leave: ip/wpa, ip/dhcp and
# factotum composed), Bluetooth through bt9p's /net/bt (status, ctl,
# scan, lescan, pair, paired) and bthid(1) for an LE mouse. Nothing here
# speaks to a radio: it reads and writes the files those serve. What
# takes seconds -- a scan, a join, pairing -- is done by a proc of its
# own, which reports on netch; the window is never held by it.

BT: con "/net/bt";
wifi_nets: array of string;		# the scan list's names, by row
wifi_rows: array of string;		# and what each row shows
wifi_sec: array of string;		# and its security: open, wpa, wpa2
bt_devs: array of (string, string);	# the device list's (addr, kind), by row
bt_names: array of string;		# and each one's name, as it gave it
wifi_known: list of string;		# networks factotum holds a key for
bt_paired: array of string;		# the paired list's addresses, by row
pairfd: ref Sys->FD;			# /net/bt/pair, held open while pairing
pairq: string;				# the question it asks now, if any
bt_hids: list of (string, int);		# (addr, group) of each bthid Connect started

netview := "ifc";	# the Network panel's view: ifc, wifi or bt
wifi_ifc: string;	# the wireless interface, if there is one

panelnetwork()
{
	wifi_ifc = wirelessifc();
	tk->cmd(top, "frame .content.nv -background " + c_bg);
	views := array[] of {("ifc", "Interfaces"), ("wifi", "Wi-Fi"), ("bt", "Bluetooth")};
	for(i := 0; i < len views; i++){
		(v, t) := views[i];
		fg := c_fg;
		bg := c_bg;
		if(v == netview){
			fg = c_bg;
			bg = c_accent;
		}
		tk->cmd(top, sys->sprint("button .content.nv.%s -text {%s} -foreground %s -background %s -activeforeground %s -activebackground %s -command {send act btview_%s}",
			v, t, fg, bg, fg, bg, v));
		tk->cmd(top, sys->sprint("pack .content.nv.%s -side left -padx 2", v));
	}
	tk->cmd(top, "pack .content.nv -side top -anchor w -pady 4");
	tk->cmd(top, sys->sprint("frame .content.sec -background %s -borderwidth 1 -relief ridge", c_border));
	tk->cmd(top, sys->sprint("frame .content.sec.in -background %s", c_bg));
	tk->cmd(top, "pack .content.sec.in -fill both -expand 1 -padx 1 -pady 1");
	tk->cmd(top, "pack .content.sec -side top -fill both -expand 1");
	case netview {
	"wifi" =>	netwifi();
	"bt" =>		netbt();
	* =>		netifcs();
	}
}

# widgets of the section, at .content.sec.in.<name>. A heading is in the
# text's colour, never the accent: these say what is so (an interface up,
# Bluetooth on), and the accent reads as a warning
shdr(name, text: string)
{
	shdrc(name, text, c_fg);
}

shdrc(name, text, colour: string)
{
	tk->cmd(top, sys->sprint("label .content.sec.in.%s -anchor w -background %s -foreground %s -text %s",
		name, c_bg, colour, tk->quote(text)));
	tk->cmd(top, sys->sprint("pack .content.sec.in.%s -side top -anchor w -padx 4 -pady 2", name));
}

slbl(name, text: string)
{
	tk->cmd(top, sys->sprint("label .content.sec.in.%s -anchor w -justify left -background %s -foreground %s -text %s",
		name, c_bg, c_fg, tk->quote(text)));
	tk->cmd(top, sys->sprint("pack .content.sec.in.%s -side top -anchor w -padx 8", name));
}

sdim(name, text: string)
{
	tk->cmd(top, sys->sprint("label .content.sec.in.%s -anchor w -justify left -background %s -foreground %s -text %s",
		name, c_bg, c_dim, tk->quote(text)));
	tk->cmd(top, sys->sprint("pack .content.sec.in.%s -side top -anchor w -padx 8", name));
}

#
# Interfaces: every network interface this machine has, as /net serves
# it -- each etherN (wired, USB or wireless, its address, link, speed)
# and the IP interfaces bound to them -- found, not assumed. Hosted, emu
# has none of its own: its /net is the host's IP (tcp, udp), and the
# host's interfaces, Wi-Fi and Bluetooth are the host's to configure.
#
netifcs()
{
	ethers := etherdirs();
	ipifcs := ipifclist();
	if(ethers == nil && ipifcs == nil){
		shdr("h", "Hosted on " + sysname());
		slbl("a", "This InferNode has no interfaces of its own.");
		slbl("b", "It reaches the network through the host's,");
		slbl("c", "by /net/tcp and /net/udp.");
		sdim("d", "The host's own settings configure its");
		sdim("e", "Ethernet, Wi-Fi and Bluetooth.");
		return;
	}
	n := 0;
	for(l := ethers; l != nil; l = tl l){
		e := hd l;
		st := tread("/net/" + e + "/ifstats", Waitfile);
		kind := "wired";
		if(field(st, "essid:") != nil || field(st, "radio:") != nil)
			kind = "wireless";
		else if(contains(st, "usb") || contains(st, "USB"))
			kind = "USB Ethernet";
		mac := trimnl(tread("/net/" + e + "/addr", Waitfile));
		# a spare instance no adapter has bound (#l2, #l3 on a board
		# whose own Ethernet is a kernel driver's) has no address:
		# it is nothing yet, so not listed
		if(mac == "" && kind == "wired")
			continue;
		stats := tread("/net/" + e + "/stats", Waitfile);
		link := field(stats, "link:");
		mbps := field(stats, "mbps:");
		line := sys->sprint("%s  %s", e, kind);
		if(link == "1")
			line += "  up";
		else if(link == "0")
			line += "  down";
		if(mbps != nil && mbps != "0")
			line += "  " + mbps + " Mbit/s";
		if(kind == "wireless" && field(st, "essid:") != nil && field(st, "status:") == "associated")
			line += "  joined: " + field(st, "essid:");
		# an interface that is down is shown dimmed; up, plain
		colour := c_fg;
		if(link == "0")
			colour = c_dim;
		shdrc(sys->sprint("e%d", n), line, colour);
		addrs := "";
		for(il := ipifcs; il != nil; il = tl il){
			(dev, as) := hd il;
			if(dev == "/net/" + e)
				addrs += " " + as;
		}
		if(addrs == "")
			addrs = " none";
		sdim(sys->sprint("m%d", n), "hardware " + mac + "   IP" + addrs);
		n++;
	}
	others := "";
	for(il := ipifcs; il != nil; il = tl il){
		(dev, as) := hd il;
		if(len dev < 10 || dev[0:10] != "/net/ether")
			others += sys->sprint("%s %s   ", dev, as);
	}
	if(others != ""){
		shdr("oh", "Other IP interfaces");
		sdim("o", others);
	}
}

netwifi()
{
	if(wifi_ifc == nil){
		shdr("h", "No Wi-Fi radio");
		if(etherdirs() == nil)
			sdim("a", "Hosted: the host's own settings configure it.");
		else
			sdim("a", "None of this machine's interfaces is wireless.");
		return;
	}
	shdr("h", "Wi-Fi on " + wifi_ifc);
	slbl("wst", wifistatusline());
	(kout, nil) := runwait("wifi" :: "-i" :: wifi_ifc :: "known" :: nil, nil, 3000);
	wifi_known = lines(kout);
	slist("wl", 6);
	for(i := 0; i < len wifi_rows; i++){
		row := wifi_rows[i];
		if(member(wifi_nets[i], wifi_known)){
			if(wifi_sec[i] == "open")
				row += "  · open: not the network the key is for";
			else
				row += "  · key in factotum";
		}
		tk->cmd(top, ".content.sec.in.wl.lb insert end " + tk->quote(row));
	}
	tk->cmd(top, "frame .content.sec.in.wb -background " + c_bg);
	tk->cmd(top, "button .content.sec.in.wb.scan -text Scan -command {send act wifiscan}");
	tk->cmd(top, "button .content.sec.in.wb.join -text {Join selected} -command {send act wifijoin}");
	tk->cmd(top, "button .content.sec.in.wb.forget -text {Forget key} -command {send act wififorget}");
	tk->cmd(top, "button .content.sec.in.wb.leave -text Leave -command {send act wifileave}");
	tk->cmd(top, "pack .content.sec.in.wb.scan .content.sec.in.wb.join .content.sec.in.wb.forget .content.sec.in.wb.leave -side left -padx 3");
	tk->cmd(top, "pack .content.sec.in.wb -side top -anchor w -padx 4 -pady 3");
	sdim("wpl", "Passphrase (none once factotum has the key):");
	tk->cmd(top, sys->sprint("entry .content.sec.in.wpass -show * -background %s -foreground %s", c_bg, c_fg));
	tk->cmd(top, "pack .content.sec.in.wpass -side top -anchor w -fill x -padx 8 -pady 2");
	tk->cmd(top, "variable wremember 0");
	tk->cmd(top, sys->sprint("checkbutton .content.sec.in.wrem -text {Also join at boot}" +
		" -variable wremember -background %s -foreground %s; pack .content.sec.in.wrem -side top -anchor w -padx 6", c_bg, c_fg));
	sdim("wrm", "  puts the passphrase on the card as plain text");
	sdim("wsv", "Keys are kept by factotum, " + keysaving());
}

# where factotum keeps a key added now, in words (factotum(4)'s secstore file)
keysaving(): string
{
	st := trimnl(tread("/mnt/factotum/secstore", Waitfile));
	if(st == nil)
		return "until restart";
	(n, f) := sys->tokenize(st, " ");
	if(n == 0 || hd f == "none")
		return "until restart:\nno secstore is unlocked";
	if(hd f == "saving" && n >= 2){
		if(hd tl f == "secstore")
			return "saved in secstore";
		return "saved in factotum's key file";
	}
	return "not saved: " + st;
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

netbt()
{
	if(tread(BT + "/status", Waitfile) == nil){
		shdr("h", "No Bluetooth");
		if(etherdirs() == nil)
			sdim("a", "Hosted: the host's own settings configure it.");
		else{
			sdim("a", "bt9p is not serving /net/bt");
			sdim("b", "(no radio, or no /n/dos/bt on the card).");
		}
		return;
	}
	(bst, up) := btstatusline();
	shdr("h", "Bluetooth " + bst);
	if(up && btwho() != "")
		sdim("hw", btwho());
	tk->cmd(top, "frame .content.sec.in.bb -background " + c_bg);
	if(up)
		tk->cmd(top, "button .content.sec.in.bb.pow -text {Turn off} -command {send act btoff}");
	else
		tk->cmd(top, "button .content.sec.in.bb.pow -text {Turn on} -command {send act bton}");
	tk->cmd(top, "button .content.sec.in.bb.scan -text Scan -command {send act btscan}");
	tk->cmd(top, "button .content.sec.in.bb.conn -text Connect -command {send act btconnect}");
	tk->cmd(top, "variable btdisc 0");
	d := btfield(BT + "/status", "discoverable");
	if(d == "1" || d == "on")
		tk->cmd(top, "variable btdisc 1");
	tk->cmd(top, sys->sprint("checkbutton .content.sec.in.disc -text {Discoverable (others can find this machine)} -variable btdisc" +
		" -command {send act btdisc} -background %s -foreground %s", c_bg, c_fg));
	tk->cmd(top, "pack .content.sec.in.bb.pow .content.sec.in.bb.scan .content.sec.in.bb.conn -side left -padx 3");
	tk->cmd(top, "pack .content.sec.in.bb -side top -anchor w -padx 4 -pady 3");
	tk->cmd(top, "pack .content.sec.in.disc -side top -anchor w -padx 6");
	sdim("bdl", "Nearby (Scan, pick one, Connect):");
	slist("bl", 5);
	for(i := 0; i < len bt_devs; i++){
		(a, k) := bt_devs[i];
		nm := bt_names[i];
		if(nm == "" || nm == "-")
			nm = "(no name)";
		tk->cmd(top, ".content.sec.in.bl.lb insert end " + tk->quote(sys->sprint("%s  %s  %s", nm, k, a)));
	}
	(nq, q) := sys->tokenize(pairq, " ");
	if(nq >= 2){
		frame := ".content.sec.in.bqb";
		tk->cmd(top, "frame " + frame + " -background " + c_bg);
		case hd q {
		"confirm" =>
			pqlabel(sys->sprint("Does %s show %s?", hd tl q, word(q, 2)));
			tk->cmd(top, "button " + frame + ".yes -text {Yes, it matches} -command {send act btyes}");
			tk->cmd(top, "button " + frame + ".no -text No -command {send act btno}");
			tk->cmd(top, "pack " + frame + ".yes " + frame + ".no -side left -padx 3");
		"passkey" =>
			pqlabel(sys->sprint("Type %s on %s, then Enter there", word(q, 2), hd tl q));
		"passkey?" =>
			pqlabel(sys->sprint("Type the number %s shows:", hd tl q));
			tk->cmd(top, sys->sprint("entry %s.pk -width 10w -background %s -foreground %s", frame, c_bg, c_fg));
			tk->cmd(top, "button " + frame + ".ok -text Send -command {send act btpasskey}");
			tk->cmd(top, "button " + frame + ".no -text Cancel -command {send act btno}");
			tk->cmd(top, "pack " + frame + ".pk " + frame + ".ok " + frame + ".no -side left -padx 3");
		}
		tk->cmd(top, "pack " + frame + " -side top -anchor w -padx 4");
	}
	tk->cmd(top, "frame .content.sec.in.pin -background " + c_bg);
	tk->cmd(top, sys->sprint("label .content.sec.in.pin.l -text {Older device's PIN:} -background %s -foreground %s", c_bg, c_dim));
	tk->cmd(top, sys->sprint("entry .content.sec.in.pin.e -show * -width 6w -background %s -foreground %s", c_bg, c_fg));
	tk->cmd(top, "button .content.sec.in.pin.set -text {Set} -command {send act btpin}");
	tk->cmd(top, "pack .content.sec.in.pin.l .content.sec.in.pin.e .content.sec.in.pin.set -side left -padx 3");
	tk->cmd(top, "pack .content.sec.in.pin -side top -anchor w -padx 4 -pady 2");
	tk->cmd(top, "frame .content.sec.in.ph -background " + c_bg);
	tk->cmd(top, sys->sprint("label .content.sec.in.ph.l -text Paired: -background %s -foreground %s", c_bg, c_dim));
	tk->cmd(top, "button .content.sec.in.ph.forget -text {Forget selected} -command {send act btforget}");
	tk->cmd(top, "pack .content.sec.in.ph.l .content.sec.in.ph.forget -side left -padx 3");
	tk->cmd(top, "pack .content.sec.in.ph -side top -anchor w -padx 4 -pady 2");
	slist("pl", 3);
	bt_paired = nil;
	for(l := readlist(BT + "/paired"); l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n < 1)
			continue;
		bt_paired = append(bt_paired, hd f);
		row := hd l;
		if(hidpid(hd f) > 0)
			row += "  · in use as a mouse";
		tk->cmd(top, ".content.sec.in.pl.lb insert end " + tk->quote(row));
	}
	# the price of the radio's coexistence mode (init and bton set it;
	# ether(3), docs/BLUETOOTH.md), said where it can be acted on; not
	# while a pairing question is up, which takes its room in the panel
	if(up && wifi_ifc != nil && nq < 2){
		sdim("wn1", "Wi-Fi shares the antenna: about half speed while");
		sdim("wn2", "a device is connected. Ethernet is not affected;");
		sdim("wn3", "turn Bluetooth off for full Wi-Fi speed.");
	}
}

pqlabel(text: string)
{
	tk->cmd(top, sys->sprint("label .content.sec.in.bq -anchor w -background %s -foreground %s -text %s",
		c_bg, c_accent, tk->quote(text)));
	tk->cmd(top, "pack .content.sec.in.bq -side top -anchor w -padx 8");
}

# the nth word of a list, from 0, or ""
word(l: list of string, n: int): string
{
	for(; n > 0 && l != nil; n--)
		l = tl l;
	if(l == nil)
		return "";
	return hd l;
}

# the etherN directories /net has, in order
etherdirs(): list of string
{
	(n, d) := readdirs("/net");
	names: list of string;
	for(i := 0; i < n; i++)
		if(len d[i].name > 5 && d[i].name[0:5] == "ether")
			names = d[i].name :: names;
	return sortstrs(names);
}

# (device, addresses) per IP interface, from /net/ipifc/N/status
ipifclist(): list of (string, string)
{
	(n, d) := readdirs("/net/ipifc");
	r: list of (string, string);
	for(i := 0; i < n; i++){
		if(d[i].name == "clone" || d[i].name == "stats")
			continue;
		ls := lines(tread("/net/ipifc/" + d[i].name + "/status", Waitfile));
		if(ls == nil)
			continue;
		(nf, f) := sys->tokenize(hd ls, " \t");
		if(nf < 2 || hd f != "device")
			continue;
		dev := hd tl f;
		# an IP interface bound to no device says "device  maxtu
		# ...", which tokenizes to a device named maxtu: there is
		# nothing to show for it
		first := hd ls;
		if(len first < 8 || first[0:7] != "device " || first[7] == ' ')
			continue;
		as := "";
		for(ls = tl ls; ls != nil; ls = tl ls){
			(na, a) := sys->tokenize(hd ls, " \t");
			if(na > 0){
				if(as != "")
					as += " ";
				as += hd a;
			}
		}
		r = (dev, as) :: r;
	}
	return r;
}

# the wireless interface: the etherN whose ifstats says it has a radio
wirelessifc(): string
{
	for(l := etherdirs(); l != nil; l = tl l){
		st := tread("/net/" + hd l + "/ifstats", Waitfile);
		if(field(st, "essid:") != nil || field(st, "radio:") != nil)
			return "/net/" + hd l;
	}
	return nil;
}

sysname(): string
{
	s := trimnl(tread("/dev/sysname", Waitfile));
	if(s == "")
		return "this host";
	return s;
}

readdirs(dir: string): (int, array of Sys->Dir)
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return (0, nil);
	all: array of Sys->Dir;
	for(;;){
		(n, a) := sys->dirread(fd);
		if(n <= 0)
			break;
		b := array[len all + n] of Sys->Dir;
		b[0:] = all;
		b[len all:] = a[0:n];
		all = b;
	}
	return (len all, all);
}

sortstrs(l: list of string): list of string
{
	a := array[len l] of string;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	for(i = 1; i < len a; i++)
		for(j := i; j > 0 && a[j] < a[j-1]; j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	r: list of string;
	for(i = len a - 1; i >= 0; i--)
		r = a[i] :: r;
	return r;
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

trimnl(s: string): string
{
	while(len s > 0 && (s[len s-1] == '\n' || s[len s-1] == ' '))
		s = s[0:len s-1];
	return s;
}

# a list in the section, at .content.sec.in.<name>.lb
slist(name: string, h: int)
{
	w := ".content.sec.in." + name;
	tk->cmd(top, sys->sprint("frame %s -background %s", w, c_bg));
	tk->cmd(top, sys->sprint("listbox %s.lb -height %dh -width 40w -font %s -selectmode browse" +
		" -yscrollcommand {%s.sb set} -background %s -foreground %s" +
		" -selectbackground %s -selectforeground %s", w, h, SFONT, w, c_bg, c_fg, c_selbg, c_seltext));
	tk->cmd(top, sys->sprint("scrollbar %s.sb -command {%s.lb yview} -background %s", w, w, c_bg));
	tk->cmd(top, sys->sprint("pack %s.sb -side left -fill y; pack %s.lb -side left -fill x -expand 1", w, w));
	tk->cmd(top, sys->sprint("pack %s -side top -anchor w -fill x -padx 4 -pady 2", w));
}

wifistatusline(): string
{
	(out, err) := runwait("wifi" :: "-i" :: wifi_ifc :: "status" :: nil, nil, 3000);
	if(err != nil)
		return "no Wi-Fi radio (" + err + ")";
	st := field(out, "status");
	es := field(out, "essid");
	ad := field(out, "address");
	sg := field(out, "signal");
	if(st != "associated")
		return "not joined (" + st + ")";
	s := "joined: " + es;
	if(ad != nil)
		s += " · " + ad;
	if(sg != nil)
		s += " · " + sg;
	return s;
}

btstatusline(): (string, int)
{
	st := tread(BT + "/status", Waitfile);
	if(st == nil)
		return ("no Bluetooth (bt9p is not at /net/bt)", 0);
	up := field(st, "up") == "yes" || field(st, "up") == "1";
	if(!up)
		return ("off", 0);
	return ("on", 1);
}

# the controller's name and address, for the line under the heading
btwho(): string
{
	st := tread(BT + "/status", Waitfile);
	s := field(st, "name");
	if((ad := field(st, "addr")) != nil){
		if(s != nil)
			s += "  ";
		s += ad;
	}
	return s;
}

btfield(path, key: string): string
{
	return field(tread(path, Waitfile), key);
}

# "key value" lines; the value is the rest of the line
field(txt, key: string): string
{
	for(l := lines(txt); l != nil; l = tl l){
		s := hd l;
		if(len s > len key && s[0:len key] == key && (s[len key] == ' ' || s[len key] == '\t')){
			v := s[len key:];
			while(len v > 0 && (v[0] == ' ' || v[0] == '\t'))
				v = v[1:];
			return v;
		}
	}
	return nil;
}

netaction(verb: string)
{
	if(len verb > 7 && verb[0:7] == "btview_"){
		netview = verb[7:];
		buildpanel(CatNetwork);
		return;
	}
	if(wifi_ifc == nil && len verb > 4 && verb[0:4] == "wifi"){
		flashstatus("no Wi-Fi radio");
		return;
	}
	case verb {
	"wifiscan" =>
		flashstatus("scanning for networks...");
		spawn worker("wifiscan", "wifi" :: "-i" :: wifi_ifc :: "scan" :: "6" :: nil, nil);
	"wifijoin" =>
		i := selected(".content.sec.in.wl.lb");
		if(i < 0 || i >= len wifi_nets){
			flashstatus("pick a network from the list first (Scan fills it)");
			return;
		}
		if(wifi_sec[i] == "open"){
			# a name a key is held for is a protected network's: an
			# open one under it is another's, or an imitation
			if(member(wifi_nets[i], wifi_known)){
				flashstatus("not joined: a key is held for " + wifi_nets[i] +
					", and this row is an open network of that name (not the one the key is for). Forget key first to join it open.");
				return;
			}
			tk->cmd(top, ".content.sec.in.wpass delete 0 end");
			flashstatus("joining " + wifi_nets[i] + " (open: no encryption)...");
			spawn worker("wifijoin", "wifi" :: "-i" :: wifi_ifc :: "-n" :: "join" :: wifi_nets[i] :: nil, nil);
			return;
		}
		pass := eget(".content.sec.in.wpass");
		if(pass == "" && !member(wifi_nets[i], wifi_known)){
			flashstatus("type the passphrase for " + wifi_nets[i] + " first");
			return;
		}
		argv := "join" :: wifi_nets[i] :: nil;
		if(tkv("wremember") == "1")
			argv = "-r" :: argv;
		argv = "wifi" :: "-i" :: wifi_ifc :: argv;
		tk->cmd(top, ".content.sec.in.wpass delete 0 end");
		flashstatus("joining " + wifi_nets[i] + " (up to a minute and a half)...");
		spawn worker("wifijoin", argv, pass + "\n");
		pass = nil;
	"wififorget" =>
		i := selected(".content.sec.in.wl.lb");
		if(i < 0 || i >= len wifi_nets){
			flashstatus("pick a network from the list first");
			return;
		}
		spawn worker("wififorget", "wifi" :: "-i" :: wifi_ifc :: "forget" :: wifi_nets[i] :: nil, nil);
	"wifileave" =>
		spawn worker("wifileave", "wifi" :: "-i" :: wifi_ifc :: "leave" :: nil, nil);
	"bton" or "btoff" =>
		v := "up";
		if(verb == "btoff")
			v = "down";
		flashstatus("Bluetooth " + v + "...");
		# Bluetooth on wants a CYW43455's (3B+, Pi 4, Pi 5) Wi-Fi power
		# save on and coexistence mode 4: they share an antenna, and
		# without them LE connections fail while Wi-Fi is associated or
		# busy. The Zero 2 W's CYW43436 keeps the firmware's own: with
		# them its Wi-Fi loses its link and stalls under load (init
		# does the same at boot)
		if(verb == "bton" && wifi_ifc != nil && wifichip(wifi_ifc) == "0x4345" &&
		   (pfd := sys->open(wifi_ifc + "/clone", Sys->OWRITE)) != nil){
			sys->fprint(pfd, "pm 2");
			sys->fprint(pfd, "btcmode 4");
		}
		spawn ctlworker(v, v);
	"btdisc" =>
		v := "off";
		if(tkv("btdisc") == "1")
			v = "on";
		spawn ctlworker("discoverable " + v, "discoverable " + v);
	"btscan" =>
		flashstatus("scanning for Bluetooth devices (classic, then LE)...");
		spawn btscanworker();
	"btconnect" =>
		i := selected(".content.sec.in.bl.lb");
		if(i < 0 || i >= len bt_devs){
			flashstatus("pick a device from the list first (Scan fills it)");
			return;
		}
		(a, k) := bt_devs[i];
		if(k == "le"){
			# an LE mouse: bthid pairs if it must and keeps it
			# connected; one bthid a device, however often Connect is
			# pressed
			if(hidpid(a) > 0){
				flashstatus(a + " is already in use as a mouse");
				return;
			}
			pidc := chan of int;
			spawn bthidrun(a, pidc);
			pid := <-pidc;
			if(pid <= 0)
				return;
			bt_hids = (a, pid) :: bt_hids;
			spawn pairwatch(a);
			flashstatus("connecting to " + a + " as a mouse; move it to wake it");
		}else{
			if(pairfd != nil){
				flashstatus("already pairing; answer or wait for that first");
				return;
			}
			pairfd = sys->open(BT + "/pair", Sys->ORDWR);
			if(pairfd == nil){
				flashstatus(sys->sprint("%s/pair: %r", BT));
				return;
			}
			flashstatus("pairing with " + a + "...");
			spawn pairworker(a, pairfd);
		}
	"btforget" =>
		i := selected(".content.sec.in.pl.lb");
		if(i < 0 || i >= len bt_paired){
			flashstatus("pick a paired device first");
			return;
		}
		# stop using it first: bthid would pair it again at its next dial
		a := bt_paired[i];
		if((pid := hidpid(a)) > 0){
			killgrp(pid);
			hiddrop(a);
		}
		spawn ctlworker("forget " + a, "forget " + a);
	"btpin" =>
		i := selected(".content.sec.in.bl.lb");
		if(i < 0 || i >= len bt_devs){
			flashstatus("pick the device from the Nearby list first (Scan fills it)");
			return;
		}
		(a, nil) := bt_devs[i];
		pin := eget(".content.sec.in.pin.e");
		tk->cmd(top, ".content.sec.in.pin.e delete 0 end");
		if(pin == ""){
			spawn ctlworker("pin " + a, "PIN for " + a + " removed");
			return;
		}
		# into bt9p's factotum, by its ctl: the PIN in the data of a write
		spawn ctlworker("pin " + a + " " + pin, "PIN for " + a + " given to factotum");
		pin = nil;
	"btpasskey" =>
		(nq, q) := sys->tokenize(pairq, " ");
		pk := eget(".content.sec.in.bqb.pk");
		if(pairfd == nil || nq < 2 || hd q != "passkey?")
			return;
		if(len pk < 1 || len pk > 6 || !alldigits(pk)){
			flashstatus("the passkey is the six digits (or fewer) the device shows");
			return;
		}
		if(sys->fprint(pairfd, "passkey %s %s", hd tl q, pk) < 0)
			flashstatus(sys->sprint("pair: %r"));
		pairq = nil;
		buildpanel(CatNetwork);
	"btyes" or "btno" =>
		if(pairfd != nil){
			ans := "yes";
			if(verb == "btno")
				ans = "no";
			# the question is "confirm <addr> <n>" or "passkey? <addr>"
			(n, f) := sys->tokenize(pairq, " ");
			if(n >= 2 && sys->fprint(pairfd, "%s %s", ans, hd tl f) < 0)
				flashstatus(sys->sprint("pair: %r"));
			pairq = nil;
			buildpanel(CatNetwork);
		}
	}
}

alldigits(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

selected(lb: string): int
{
	s := tk->cmd(top, lb + " curselection");
	if(s == nil || len s == 0 || s[0] < '0' || s[0] > '9')
		return -1;
	return int s;
}

# a worker's report: "<what>\n<text>"
netresult(r: string)
{
	what := r;
	txt := "";
	for(i := 0; i < len r; i++)
		if(r[i] == '\n'){
			what = r[0:i];
			txt = r[i+1:];
			break;
		}
	case what {
	"wifiscan" =>
		wifi_nets = nil;
		wifi_rows = nil;
		wifi_sec = nil;
		for(l := lines(txt); l != nil; l = tl l){
			# signal channel security essid
			(n, f) := sys->tokenize(hd l, " ");
			if(n < 4)
				continue;
			sg := hd f;
			ch := hd tl f;
			sec := hd tl tl f;
			es := hd tl tl tl f;
			for(f = tl tl tl tl f; f != nil; f = tl f)
				es += " " + hd f;
			wifi_nets = append(wifi_nets, es);
			wifi_sec = append(wifi_sec, sec);
			# a driver that measures no signal says 0: say nothing
			row := es + "   ch " + ch + "  " + sec;
			if(sg != "0")
				row += "  " + sg + " dBm";
			wifi_rows = append(wifi_rows, row);
		}
		if(category == CatNetwork)
			buildpanel(CatNetwork);
		flashstatus(sys->sprint("%d networks", len wifi_nets));
	"btscan" =>
		bt_devs = nil;
		bt_names = nil;
		# named devices first, in the order found; the unnamed
		# (phones and beacons that send no name: nothing a person
		# can pick by) after them
		for(pass := 0; pass < 2; pass++)
		for(l := lines(txt); l != nil; l = tl l){
			(n, f) := sys->tokenize(hd l, " ");
			if(n < 2)
				continue;
			nm := rest(f, 2);
			named := nm != "" && nm != "-";
			if(named != (pass == 0))
				continue;
			bt_devs = appendd(bt_devs, (hd f, hd tl f));
			bt_names = append(bt_names, nm);
		}
		if(category == CatNetwork)
			buildpanel(CatNetwork);
		flashstatus(sys->sprint("%d devices", len bt_devs));
	"pairq" =>
		# "confirm <addr> <n>", "passkey <addr> <n>" or "passkey? <addr>":
		# shown, answered by the panel's buttons
		pairq = txt;
		netview = "bt";
		if(category == CatNetwork)
			buildpanel(CatNetwork);
		flashstatus("Bluetooth pairing needs you: see the Bluetooth view");
	"bthidgone" =>
		# "<addr>\n<why>": a bthid Connect started has ended
		(nil, f) := sys->tokenize(txt, "\n");
		if(f != nil){
			hiddrop(hd f);
			why := "stopped";
			if(tl f != nil)
				why = hd tl f;
			flashstatus(hd f + ": mouse " + why);
		}
		if(category == CatNetwork)
			buildpanel(CatNetwork);
	* =>
		flashstatus(txt);
		if(category == CatNetwork)
			buildpanel(CatNetwork);
	}
	tk->cmd(top, "update");
}

# a command run in-process, its output (stdout and stderr) on c
worker(what: string, argv: list of string, input: string)
{
	(out, err) := runwait(argv, input, Waitjoin);
	if(err != nil){
		if(out != nil)
			err = out;
		netch <-= what + "\n" + err;
		return;
	}
	if(what == "wifiscan")
		netch <-= what + "\n" + out;
	else
		netch <-= what + "\n" + lastline(out);
}

# a line to /net/bt/ctl; what is said of it is label, never cmd, which
# may hold a PIN
ctlworker(cmd, label: string)
{
	c := chan[1] of (string, string);
	pidc := chan of int;
	spawn writer(pidc, BT + "/ctl", cmd, c);
	cmd = nil;
	(nil, err) := twaitk(c, <-pidc :: nil, BT + "/ctl", Waitllmctl);
	if(err != nil)
		netch <-= "bt\n" + label + ": " + err;
	else
		netch <-= "bt\n" + label + ": done";
}

# a classic inquiry then an LE scan; "<addr> classic|le" per device
btscanworker()
{
	out := "";
	for(l := readlist(BT + "/scan"); l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n >= 1)
			out += hd f + " classic " + rest(f, 3) + "\n";
	}
	for(l = readlist(BT + "/lescan"); l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n >= 1)
			out += hd f + " le " + rest(f, 3) + "\n";
	}
	netch <-= "btscan\n" + out;
}

# words n onward, the device's name
rest(f: list of string, n: int): string
{
	for(; n > 0 && f != nil; n--)
		f = tl f;
	s := "";
	for(; f != nil; f = tl f){
		if(s != "")
			s += " ";
		s += hd f;
	}
	return s;
}

# "pair <addr>" with /net/bt/pair held open: its questions to the panel,
# answered by its buttons, until "paired" or "failed"
pairworker(addr: string, fd: ref Sys->FD)
{
	# the panel has a screen and Yes and No, so the pairing is one that
	# protects against a man in the middle (numeric comparison, or a
	# passkey) rather than Just Works; bt9p's setting is put back after
	was := btfield(BT + "/status", "iocap");
	if(was == nil)
		was = "none";
	setiocap("yesno");
	c := chan[1] of (string, string);
	wpidc := chan of int;
	spawn writer(wpidc, BT + "/ctl", "pair " + addr, c);
	wpid := <-wpidc;
	lc := chan[16] of string;
	pidc := chan of int;
	spawn pairreader(fd, lc, pidc);
	rpid := <-pidc;
	t := chan[1] of int;
	spawn after(t, 90000);
	result := "";
	while(result == ""){
		alt {
		ln := <-lc =>
			if(ln == nil)
				result = "pairing with " + addr + " ended";
			else if(len ln > 7 && (ln[0:7] == "confirm" || ln[0:7] == "passkey"))
				netch <-= "pairq\n" + ln;
			else if(len ln > 6 && (ln[0:6] == "paired" || ln[0:6] == "failed"))
				result = ln;
		(nil, err) := <-c =>
			if(err != nil)
				result = "pair " + addr + ": " + err;
		<-t =>
			result = "pairing with " + addr + " took too long; given up";
		}
	}
	kill(rpid);
	kill(wpid);
	setiocap(was);
	if(pairfd == fd){
		pairfd = nil;
		pairq = nil;
	}
	if(result == "")
		result = "pairing with " + addr + " ended";
	netch <-= "bt\n" + result;
}

# the group a command leads (runinner's NEWPGRP), never Settings's own
killgrp(pid: int)
{
	if(pid <= 0 || pid == sys->pctl(0, nil))
		return;
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

setiocap(v: string)
{
	c := chan[1] of (string, string);
	pidc := chan of int;
	spawn writer(pidc, BT + "/ctl", "iocap " + v, c);
	twaitk(c, <-pidc :: nil, BT + "/ctl", Waitctl);
}

pairreader(fd: ref Sys->FD, lc: chan of string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[512] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		for(l := lines(string buf[0:n]); l != nil; l = tl l)
			lc <-= hd l;
	lc <-= nil;
}

# bthid(1) on one device, in a group of its own whose leader's pid goes
# on pidc (0 if it could not start): Forget kills the group, which ends
# its dialling, so a device forgotten is not paired again by its next
# dial. bthid dials for as long as it runs; if it ever ends, the panel
# is told, so it can be started again.
bthidrun(addr: string, pidc: chan of int)
{
	m := load Runnable "/dis/bthid.dis";
	if(m == nil){
		pidc <-= 0;
		netch <-= sys->sprint("bt\ncannot load bthid: %r");
		return;
	}
	pidc <-= sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	err := "";
	{
		m->init(ctxt_g, "bthid" :: addr :: nil);
	} exception e {
	"*" =>
		err = e;
	}
	netch <-= "bthidgone\n" + addr + "\n" + err;
}

# the pid of the bthid group using addr, or 0
hidpid(addr: string): int
{
	for(l := bt_hids; l != nil; l = tl l){
		(a, pid) := hd l;
		if(a == addr)
			return pid;
	}
	return 0;
}

hiddrop(addr: string)
{
	r: list of (string, int);
	for(l := bt_hids; l != nil; l = tl l)
		if((hd l).t0 != addr)
			r = hd l :: r;
	bt_hids = r;
}

# bthid pairs as it dials, and says nothing to the panel when it has:
# watch the paired list for the device, so the panel shows it once it
# is there, and says so if it is not after a minute (a mouse asleep is
# not dialled until it is moved)
pairwatch(addr: string)
{
	for(i := 0; i < 60; i++){
		for(l := readlist(BT + "/paired"); l != nil; l = tl l){
			(n, f) := sys->tokenize(hd l, " ");
			if(n >= 1 && hd f == addr){
				netch <-= "bt\n" + addr + " paired; in use as a mouse";
				return;
			}
		}
		sys->sleep(1000);
	}
	netch <-= "bt\n" + addr + " not paired yet: move it, or put it in pairing mode";
}

# argv run in-process; its stdout and stderr gathered; input on its stdin
runwait(argv: list of string, input: string, ms: int): (string, string)
{
	c := chan[1] of (string, string);
	pidc := chan[2] of int;
	spawn runcmd(pidc, argv, input, c);
	# runcmd's pid, then the command's group's
	p1 := <-pidc;
	p2 := <-pidc;
	pids := p1 :: nil;
	if(p2 > 0)
		pids = -p2 :: pids;
	return twaitk(c, pids, hd argv, ms);
}

#
# The module is loaded by the proc that runs it, not here: a command's
# module data can hold an fd (wifi keeps stderr), an fd holds its fd
# group, and a module held here kept the pipe's writing end open, so
# the read below never saw its end.
#
runcmd(pidc: chan of int, argv: list of string, input: string, c: chan of (string, string))
{
	pidc <-= sys->pctl(0, nil);
	out := array[2] of ref Sys->FD;
	in := array[2] of ref Sys->FD;
	if(sys->pipe(out) < 0 || sys->pipe(in) < 0){
		pidc <-= -1;
		c <-= (nil, sys->sprint("pipe: %r"));
		return;
	}
	done := chan[1] of string;
	spawn runinner(pidc, argv, out[1], in[0], done);
	out[1] = nil;
	in[0] = nil;
	if(input != nil)
		sys->fprint(in[1], "%s", input);
	in[1] = nil;
	txt := "";
	buf := array[8192] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(out[0], buf[cut:], len buf - cut)) > 0){
		whole := sys->utfbytes(buf, cut + n);
		txt += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	# The output has ended, so the command's proc has gone, and it
	# said how before it went, unless it left by exit, as sh -c does
	# when its script succeeds: then there is nothing to wait for.
	err: string;
	alt {
	err = <-done =>
		;
	* =>
		;
	}
	c <-= (txt, err);
}

runinner(pidc: chan of int, argv: list of string, out, in: ref Sys->FD, done: chan of string)
{
	sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	pidc <-= sys->pctl(0, nil);
	sys->dup(in.fd, 0);
	sys->dup(out.fd, 1);
	sys->dup(out.fd, 2);
	out = in = nil;
	m := load Runnable "/dis/" + hd argv + ".dis";
	if(m == nil){
		done <-= sys->sprint("cannot load %s: %r", hd argv);
		return;
	}
	err: string;
	{
		m->init(ctxt_g, argv);
	} exception e {
	"fail:*" =>
		err = e[5:];
	"*" =>
		err = e;
	}
	done <-= err;
}

lastline(s: string): string
{
	l := lines(s);
	last := "";
	for(; l != nil; l = tl l)
		last = hd l;
	return last;
}

lines(s: string): list of string
{
	(nil, l) := sys->tokenize(s, "\n");
	return l;
}

readlist(path: string): list of string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	txt := "";
	buf := array[8192] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[cut:], len buf - cut)) > 0){
		whole := sys->utfbytes(buf, cut + n);
		txt += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	return lines(txt);
}

append(a: array of string, s: string): array of string
{
	b := array[len a + 1] of string;
	b[0:] = a;
	b[len a] = s;
	return b;
}

appendd(a: array of (string, string), d: (string, string)): array of (string, string)
{
	b := array[len a + 1] of (string, string);
	b[0:] = a;
	b[len a] = d;
	return b;
}
