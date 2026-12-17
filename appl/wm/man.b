implement WmMan;

#
# wm/man - manual page viewer
#
# A page is laid out by Parseman (troff -man) in a proc of its own and
# its lines arrive on a channel in the main loop, so the window answers
# while a long page is set, and going elsewhere stops the layout.
#
# The window is Charon's, for manual pages: a bar with Back, Forward
# and an entry, the page, a status line; the same keys, menu and
# buttons.
# In the entry:
#	[section ...] title ...	open the page (several matches: a list)
#	/text  or  ?text	find forwards or backwards; Enter again, the next
# In the page, button 1 on a link follows it: a reference (sh(1)) to
# its page, a web address to the plumber.  A drag selects.  Button 2
# is the menu.  Button 3 is Plan 9's look: it follows the link under
# it, or plumbs the word or the selection.
# Keys, at the page: Up/Down, PgUp/PgDn, space, Home/End scroll;
# Backspace or Left goes back, Right forward; Ctrl-L the entry; Ctrl-F
# find, Ctrl-G find next; Ctrl-A select all, Ctrl-C copy; Escape back
# to the page; Ctrl-Q quit.  Anything else typed at the page goes to
# the entry.
#
# Its files (appfs(2): ctl, state, view, posted as #sman/fs) are how
# Veltro's man tool drives it.  It follows the theme (lucitheme(2)).
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font: import draw;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include "tkclient.m";
	tkclient: Tkclient;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "string.m";
	str: String;

include "man.m";
	parser: Parseman;
	Text, Metrics: import Parseman;

include "arg.m";

include "keyboard.m";

include "plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;

include "icon.m";
	icon: Icon;

include "lucitheme.m";
	lucitheme: Lucitheme;
	Theme: import lucitheme;

include "appfs.m";
	appfs: Appfs;

WmMan: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# The page is set in Go, as Xenith's and wm/page's documents are.
ROMAN:	con "/fonts/combined/go.14.font";
BOLD:	con "/fonts/combined/go.bold.14.font";
ITALIC:	con "/fonts/combined/go.italic.14.font";
# where Go's roman is another font at another size (a phone's boot binds
# one over it), the bold that boot scales with it
BOLD2:	con "/fonts/combined/unicode.sans.bold.14.font";
MEASURE: con 46;	# ems: the longest line set, however wide the window
MANDIR:	con "/man";
FIRST:	con "/man/1/man";	# shown when no page is asked for
GAP:	con 12;		# pixels the text widget keeps for itself at its edges
ICONSZ:	con 16;
UPDATE:	con 32;		# lines set between repaints

Kbs:	con 8;
Kesc:	con 16r1b;

# a pointing hand over a link: Charon's, which is wm/wm's own
HANDCURSOR: con "cursor -5 0 16 32 06000f000f000f000fc00ff86ffeffffffff7ffe7fff3fff3ffe1ffc0ffc0ffc060009000900090009c009386926992588054802400120012002100408040ffc";

# What Parseman asks to measure text.
W: adt {
	textwidth: fn(w: self ref W, t: Text): int;
};

# A place in the history: a file, or the words that were looked up.
Hist: adt {
	file:	int;
	what:	string;
	top:	string;	# where its view was when it was left (a yview fraction)
};

top:	ref Toplevel;
rfont:	ref Font;
bfont:	ref Font;
ifont:	ref Font;	# nil: no italic of the roman's size; italics are a second colour
bold := BOLD;
margin := 0;		# pixels left clear each side of the text
stderr:	ref Sys->FD;

hist:	array of ref Hist;
nhist := 0;
hpos := -1;

title := "man";
pagew := 0;		# width the page shown was laid out for

# the layout under way
linec:	chan of list of (int, Text);
pidc:	chan of int;	# the layout proc says which it is
layoutpid := -1;
nlines := 0;
laying := 0;		# lines are still to come
waiting: chan of string;	# a ctl "open" answered when its page is set

dests:	array of string;	# tag L<i> leads to dests[i]
nlinks := 0;
tabtags: list of (string, string);	# tab stops, the tag that sets them

findpat := "";
findback := 0;
findfrom := "";		# start and end of the last match
findto := "";

plumbed := 0;
hover := "";		# the link the pointer is over
appreqs: chan of ref Appfs->Req;
tether:	ref Sys->FD;	# the served files go with it (appfs(2))

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;
	parser = load Parseman Parseman->PATH;
	if(tk == nil || tkclient == nil || bufio == nil || str == nil || parser == nil){
		sys->fprint(stderr, "man: cannot load a module: %r\n");
		raise "fail:load";
	}
	parser->init();
	lucitheme = load Lucitheme Lucitheme->PATH;
	icon = load Icon Icon->PATH;
	plumbmsg = load Plumbmsg Plumbmsg->PATH;
	if(plumbmsg != nil && plumbmsg->init(1, nil, 0) >= 0)
		plumbed = 1;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();
	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(stderr, "man: no window context\n");
		raise "fail:no context";
	}

	wmctl: chan of string;
	(top, wmctl) = tkclient->toplevel(ctxt, "-width 680 -height 520", "man", Tkclient->Appl);
	rfont = openfont(ROMAN);
	# a face of another height would set the lines it is in apart
	bfont = Font.open(top.display, BOLD);
	if(bfont == nil || bfont.height != rfont.height){
		bold = BOLD2;
		bfont = openfont(bold);
	}
	ifont = Font.open(top.display, ITALIC);
	if(ifont != nil && ifont.height != rfont.height)
		ifont = nil;
	margin = rfont.width("m");
	if(icon != nil && icon->init(top.display) != nil)
		icon = nil;

	# buffered: a send from inside tk->cmd must not wait for this loop
	act := chan[16] of string;
	tk->namechan(top, act, "act");
	themec := chan[1] of int;
	appreqs = chan of ref Appfs->Req;
	pidc = chan of int;

	buildui();
	args(argv);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);
	startfs();
	spawn themelistener(themec);
	show();

	for(;;) alt {
	s := <-top.ctxt.kbd =>
		key(s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or
	s = <-top.wreq or
	s = <-wmctl =>
		tkclient->wmctl(top, s);
		if(s == "retheme")
			retheme();
	<-themec =>
		# a theme switch with no window manager to say so (Lucifer's zone)
		tkclient->wmctl(top, "retheme");
		retheme();
	line := <-linec =>
		setline(line);
	a := <-act =>
		action(a);
	r := <-appreqs =>
		request(r);
	}
}

openfont(path: string): ref Font
{
	f := Font.open(top.display, path);
	if(f == nil)
		f = Font.open(top.display, "*default*");
	return f;
}

W.textwidth(nil: self ref W, t: Text): int
{
	f := rfont;
	if(t.heading > 0 || t.font == Parseman->FONT_BOLD)
		f = bfont;
	else if(t.font == Parseman->FONT_ITALIC && ifont != nil)
		f = ifont;
	return f.width(t.text);
}

#
# The window
#

buildui()
{
	cmds := array[] of {
		# the window keeps the size it was made at, whatever its parts ask
		"pack propagate . 0",
		"frame .bar",
		"button .bar.back -text {<} -command {send act back}",
		"button .bar.fwd -text {>} -command {send act forward}",
		"entry .bar.e",
		"pack .bar.back .bar.fwd -side left",
		"pack .bar.e -side left -fill x -expand 1",
		"frame .view",
		"scrollbar .view.sb -command {.view.t yview}",
		# -state disabled: nothing typed or pasted changes the page
		"text .view.t -state disabled -wrap none -spacing1 1 -spacing3 2 -font " + ROMAN +
			" -yscrollcommand {.view.sb set}",
		"pack .view.sb -side left -fill y",
		"pack .view.t -side left -fill both -expand 1",
		"label .status -anchor w",
		"pack .bar -side top -fill x",
		"pack .status -side bottom -fill x",
		"pack .view -side top -fill both -expand 1",

		"menu .ctx",
		".ctx add command -label {Back} -command {send act back}",
		".ctx add command -label {Forward} -command {send act forward}",
		".ctx add command -label {Find...} -command {send act find}",
		".ctx add command -label {Find next} -command {send act next}",
		".ctx add separator",
		".ctx add command -label {Copy} -command {send act copy}",
		".ctx add command -label {Select all} -command {send act selectall}",
		".ctx add separator",
		".ctx add command -label {Quit} -command {send act quit}",

		"bind .bar.e <Key-\n> {send act enter}",
		# a disabled text takes no focus of its own: keys follow the click
		"bind .view.t <Button-1> +{focus .view.t}",
		"bind .view.t <ButtonRelease-1> +{send act click %x %y}",
		# the pointer coming onto a link, and leaving one
		".view.t tag bind link <Enter> {send act hover %x %y}",
		".view.t tag bind link <Leave> {send act hover}",
		"bind .view.t <ButtonPress-2> {send act menu %X %Y}",
		"bind .view.t <Motion-Button-2> {}",
		"bind .view.t <ButtonRelease-3> {send act look %x %y}",
		"bind .view.t <Motion-Button-3> {}",
		"bind .view <Configure> {send act resized}",
		"focus .view.t",
	};
	for(i := 0; i < len cmds; i++)
		cmd(cmds[i]);
	glyphs();
	colours();
}

# Back and Forward as glyphs in the theme's text colour (icon(2));
# without them the buttons keep their letters.
glyphs()
{
	if(icon == nil)
		return;
	c := gettheme().text;
	if(icon->tkimage(top, "manback", "arrow-left", ICONSZ, c) == nil)
		cmd(".bar.back configure -image manback");
	if(icon->tkimage(top, "manfwd", "arrow-right", ICONSZ, c) == nil)
		cmd(".bar.fwd configure -image manfwd");
}

# The page's own colours.  The widgets take theirs from Tk, which a
# theme switch repaints (tkclient's "retheme"); only what the page
# means by a colour is set here.
colours()
{
	th := gettheme();
	cmd(".view.t tag configure heading -font " + bold);
	cmd(".view.t tag configure bold -font " + bold);
	if(ifont != nil)
		cmd(".view.t tag configure italic -font " + ITALIC);
	else
		cmd(".view.t tag configure italic -foreground " + col(th.text2));
	cmd(".view.t tag configure link -foreground " + col(th.accent));
	cmd(".view.t tag configure match -background " + col(th.accent) + " -foreground " + col(th.bg));
}

retheme()
{
	glyphs();
	colours();
	cmd("update");
}

themelistener(c: chan of int)
{
	if(lucitheme == nil)
		return;
	w := lucitheme->watch();
	for(;;){
		<-w;
		alt {
		c <-= 1 => ;
		* => ;
		}
	}
}

gettheme(): ref Theme
{
	th: ref Theme;
	if(lucitheme != nil)
		th = lucitheme->gettheme();
	if(th == nil)
		th = ref Theme;
	return th;
}

# a theme's colour (RRGGBBAA) as Tk writes one
col(v: int): string
{
	return sys->sprint("#%.6x", (v >> 8) & 16rFFFFFF);
}

status(s: string)
{
	cmd(".status configure -text " + tk->quote(s));
}

#
# History
#

args(argv: list of string)
{
	files := 0;
	arg := load Arg Arg->PATH;
	if(arg != nil){
		arg->init(argv);
		arg->setusage("wm/man [section ...] title ...\n       wm/man -f file ...");
		while((c := arg->opt()) != 0)
			case c {
			'f' =>	files = 1;
			* =>	arg->usage();
			}
		argv = arg->argv();
	}else if(argv != nil)
		argv = tl argv;

	if(files){
		for(; argv != nil; argv = tl argv)
			push(ref Hist(1, hd argv, ""));
		if(nhist > 0)
			hpos = 0;
	}else if(argv != nil){
		s := "";
		for(; argv != nil; argv = tl argv)
			s += " " + hd argv;
		push(ref Hist(0, s[1:], ""));
	}
	if(nhist == 0)
		push(ref Hist(1, FIRST, ""));
}

# Add h after the place shown, dropping what was forward of it.
push(h: ref Hist)
{
	leave();
	nhist = hpos + 1;
	if(nhist >= len hist){
		n := array[2*nhist + 8] of ref Hist;
		n[0:] = hist[0:nhist];
		hist = n;
	}
	hist[nhist++] = h;
	hpos = nhist - 1;
}

# remember where the view of the page being left was
leave()
{
	if(hpos < 0 || hpos >= nhist)
		return;
	(nil, f) := sys->tokenize(cmd(".view.t yview"), " ");
	if(f != nil)
		hist[hpos].top = hd f;
}

go(h: ref Hist)
{
	push(h);
	show();
}

move(d: int)
{
	if(hpos + d < 0 || hpos + d >= nhist)
		return;
	leave();
	hpos += d;
	show();
}

# A link's target, or what was typed: a path is a file, anything else
# sections and titles.
target(s: string): ref Hist
{
	if(s[0] == '/')
		return ref Hist(1, s, "");
	return ref Hist(0, s, "");
}

#
# Showing a page
#

# Show the current place: a file is laid out; words are looked up, and
# one page found is laid out, several are listed.
show()
{
	stoplayout();
	# the text under the pointer goes with no Leave: no link is under it
	over(nil);
	cmd(".view.t delete 1.0 end");
	nlinks = 0;
	nlines = 0;
	findfrom = findto = "";
	pagew = textwidth();
	state := "normal";
	if(hpos <= 0)
		state = "disabled";
	cmd(".bar.back configure -state " + state);
	state = "normal";
	if(hpos >= nhist-1)
		state = "disabled";
	cmd(".bar.fwd configure -state " + state);

	h := hist[hpos];
	path := h.what;
	if(!h.file){
		pages := lookup(h.what);
		if(pages == nil || tl pages != nil){
			settitle(h.what);
			listpages(h.what, pages);
			return;
		}
		(nil, nil, path) = hd pages;
	}
	settitle(pagename(path));
	em := rfont.width("m");
	m := Metrics(pagew, 96, em, rfont.width("n"), rfont.height, 3*em, 2*em);
	linec = chan[UPDATE] of list of (int, Text);
	laying = 1;
	spawn layout(path, m, linec, pidc);
	layoutpid = <-pidc;
}

# The width to set a page in: the window's less the margins, and no
# more than a line is comfortably read at.
textwidth(): int
{
	em := rfont.width("m");
	w := int cmd(".view.t cget -actwidth") - GAP - 2*margin;
	if(w > MEASURE*em)
		w = MEASURE*em;
	if(w < 10*em)
		w = 10*em;
	return w;
}

# The layout proc.  Its lines go to c, which is this layout's alone:
# one stopped half way leaves nothing in the next one's page.  A nil
# line is its last.
layout(path: string, m: Metrics, c: chan of list of (int, Text), pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil){
		c <-= (0, Text(Parseman->FONT_ROMAN, 0, sys->sprint("cannot open %s: %r", path), 0, nil)) :: nil;
		c <-= nil;
	}else
		parser->parseman(fd, m, 0, ref W, c);
}

stoplayout()
{
	if(layoutpid != -1){
		fd := sys->open("/prog/" + string layoutpid + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
		layoutpid = -1;
	}
	linec = chan of list of (int, Text);	# nothing sends on it
	laying = 0;
	answer(nil);
}

# the page asked for through ctl is set (or was given up for another)
answer(e: string)
{
	if(waiting != nil){
		waiting <-= e;
		waiting = nil;
	}
}

# One line from the layout, or nil at its end: (offset, text) runs, an
# offset the pixel column the text starts at.  The offsets become the
# line's tab stops and each such text follows a tab, so columns line up
# whatever the fonts; the line goes to Tk as one insert.
setline(line: list of (int, Text))
{
	if(line == nil){
		laying = 0;
		layoutpid = -1;
		if(hist[hpos].top != "")
			cmd(".view.t yview moveto " + hist[hpos].top);
		cmd("update");
		answer(nil);
		changed();
		return;
	}
	line = links(line);
	# every line starts at a stop, the margin at least
	stops := "";
	last := 0;
	for(l := line; l != nil; l = tl l){
		(off, nil) := hd l;
		if(off != 0 || l == line){
			last = off + margin;
			stops += " " + string last;
		}
	}
	ttag := tabtag(stops[1:] + " " + string (last + 3*rfont.width("m"))) + " ";

	# texts of one style go in together; the line's first carries its stops
	ins := "";
	text := "";
	cur := "";
	for(l = line; l != nil; l = tl l){
		(off, t) := hd l;
		st := style(t);
		if(l != line && st != cur){
			ins += " " + tk->quote(text) + " {" + ttag + cur + "}";
			ttag = "";
			text = "";
		}
		cur = st;
		if(off != 0 || l == line)
			text[len text] = '\t';
		text += t.text;
	}
	ins += " " + tk->quote(text + "\n") + " {" + ttag + cur + "}";
	cmd(".view.t insert end" + ins);
	if(++nlines % UPDATE == 0)
		cmd("update");
}

# The line with each link a text of its own.  Parseman marks the
# references written with a font macro (.IR sh (1)) and gives them the
# punctuation after; one ends at its ")".  In plain text a word that is
# a reference (sh(1)) or a web address is a link too.
links(line: list of (int, Text)): list of (int, Text)
{
	r: list of (int, Text);
	for(; line != nil; line = tl line){
		(off, t) := hd line;
		rest := t.text;
		if(t.link != nil){
			for(i := 0; i < len rest && rest[i] != ')'; i++)
				;
			if(i >= len rest - 1){
				r = (off, t) :: r;
				continue;
			}
			t.text = rest[0:i+1];
			r = (off, t) :: r;
			off = 0;
			rest = rest[i+1:];
		}
		for(;;){
			(i, j, where) := linkin(rest);
			if(where == nil)
				i = len rest;
			if(i > 0 || rest == ""){
				r = (off, Text(t.font, t.attr, rest[0:i], t.heading, nil)) :: r;
				off = 0;
			}
			if(where == nil)
				break;
			r = (off, Text(t.font, t.attr, rest[i:j], t.heading, where)) :: r;
			off = 0;
			rest = rest[j:];
			if(rest == "")
				break;
		}
	}
	line = nil;
	for(; r != nil; r = tl r)
		line = hd r :: line;
	return line;
}

# The first word of s that is a link: where it starts and ends, less
# the punctuation round it, and where it leads; nil if there is none.
linkin(s: string): (int, int, string)
{
	b: int;
	for(a := 0; a < len s; a = b){
		while(a < len s && isspace(s[a]))
			a++;
		for(b = a; b < len s && !isspace(s[b]); b++)
			;
		while(a < b && str->in(s[a], "(<[\"'"))
			a++;
		if(isurl(s[a:b])){
			j := b;
			while(j > a && str->in(s[j-1], ".,;:!?)]}>\"'"))
				j--;
			return (a, j, s[a:j]);
		}
		# name(section)
		for(p := a; p < b && s[p] != '('; p++)
			if(!(isalnum(s[p]) || str->in(s[p], "-_.+")))
				break;
		if(p == a || p >= b || s[p] != '(')
			continue;
		for(q := p+1; q < b && s[q] >= '0' && s[q] <= '9'; q++)
			;
		# not the page's own name, as its first and last lines have it
		if(q > p+1 && q < b && s[q] == ')' && str->tolower(s[a:q+1]) != str->tolower(title))
			return (a, q+1, s[p+1:q] + " " + s[a:p]);
	}
	return (0, 0, nil);
}

isalnum(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9';
}

isurl(s: string): int
{
	return prefix("http://", s) || prefix("https://", s);
}

prefix(p, s: string): int
{
	return len s >= len p && s[0:len p] == p;
}

isspace(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n';
}

# the tags for a text: its font, and for a reference its colour and the
# tag that says where it leads
style(t: Text): string
{
	s := "";
	if(t.heading > 0)
		s = "heading";
	else if(t.font == Parseman->FONT_BOLD)
		s = "bold";
	else if(t.font == Parseman->FONT_ITALIC)
		s = "italic";
	if(t.link != nil)
		s += " link " + linktag(t.link);
	return s;
}

# The tag naming a link's target.  Tags are kept from page to page
# (deleting the text empties them) and say only which link this is;
# one binding on the widget follows whichever is under the pointer.
linktag(where: string): string
{
	if(nlinks > 0 && dests[nlinks-1] == where)
		return "L" + string (nlinks-1);
	if(nlinks >= len dests){
		n := array[2*nlinks + 32] of string;
		n[0:] = dests[0:nlinks];
		dests = n;
	}
	dests[nlinks] = where;
	return "L" + string nlinks++;
}

tabtag(stops: string): string
{
	for(l := tabtags; l != nil; l = tl l){
		(s, name) := hd l;
		if(s == stops)
			return name;
	}
	name := "T" + string len tabtags;
	cmd(".view.t tag configure " + name + " -tabs {" + stops + "}");
	tabtags = (stops, name) :: tabtags;
	return name;
}

# Several pages, or none, for what was asked: each a link to its file.
listpages(what: string, pages: list of (string, string, string))
{
	R: con Parseman->FONT_ROMAN;
	setline((0, Text(R, 0, "Manual pages for " + what, 1, nil)) :: nil);
	setline((0, Text(R, 0, "", 0, nil)) :: nil);
	if(pages == nil)
		setline((3*rfont.width("m"), Text(R, 0, "None.", 0, nil)) :: nil);
	indent := 3*rfont.width("m");
	wid := 0;
	for(l := pages; l != nil; l = tl l){
		(sec, name, nil) := hd l;
		if((w := rfont.width(name + "(" + sec + ")")) > wid)
			wid = w;
	}
	for(l = pages; l != nil; l = tl l){
		(sec, name, path) := hd l;
		setline((indent, Text(R, 0, name + "(" + sec + ")", 0, path)) ::
			(indent + wid + 2*rfont.width("m"), Text(R, 0, path, 0, nil)) :: nil);
	}
	setline(nil);
}

settitle(s: string)
{
	title = s;
	status(s);
	tkclient->settitle(top, "man " + s);
}

# /man/1/sh is sh(1); any other file its own name
pagename(path: string): string
{
	(n, f) := sys->tokenize(path, "/");
	if(n == 3 && hd f == "man")
		return hd tl tl f + "(" + hd tl f + ")";
	return path;
}

#
# Looking a title up: /man/<section>/INDEX has a line "title file" for
# each name a page is known by.
#

# what is "[section ...] title ..."; the pages are (section, title, file),
# each file once, in the order of the sections.
lookup(what: string): list of (string, string, string)
{
	(nil, words) := sys->tokenize(what, " \t");
	secs: list of string;
	for(; words != nil && isdir(MANDIR + "/" + hd words); words = tl words)
		secs = hd words :: secs;
	if(secs == nil)
		secs = sections();
	else
		secs = rev(secs);

	found: list of (string, string, string);
	for(; words != nil; words = tl words){
		name := str->tolower(hd words);
		for(sl := secs; sl != nil; sl = tl sl){
			sec := hd sl;
			n := 0;
			dir := MANDIR + "/" + sec + "/";
			if((b := bufio->open(dir + "INDEX", Sys->OREAD)) != nil){
				while((line := b.gets('\n')) != nil){
					(nf, f) := sys->tokenize(line, " \t\n");
					if(nf >= 2 && hd f == name && !has(found, dir + hd tl f)){
						found = (sec, name, dir + hd tl f) :: found;
						n++;
					}
				}
			}
			# a page the index does not have yet
			if(n == 0 && isfile(dir + name) && !has(found, dir + name))
				found = (sec, name, dir + name) :: found;
		}
	}
	r: list of (string, string, string);
	for(; found != nil; found = tl found)
		r = hd found :: r;
	return r;
}

has(l: list of (string, string, string), path: string): int
{
	for(; l != nil; l = tl l){
		(nil, nil, p) := hd l;
		if(p == path)
			return 1;
	}
	return 0;
}

# the manual's sections, in order: the directories of /man with an INDEX
sections(): list of string
{
	fd := sys->open(MANDIR, Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of string;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(d[i].mode & Sys->DMDIR && isfile(MANDIR + "/" + d[i].name + "/INDEX"))
				l = d[i].name :: l;
	}
	a := array[len l] of string;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	# few enough for an insertion sort; 10 after 9
	for(i = 1; i < len a; i++){
		s := a[i];
		for(j := i; j > 0 && secless(s, a[j-1]); j--)
			a[j] = a[j-1];
		a[j] = s;
	}
	for(i = len a - 1; i >= 0; i--)
		l = a[i] :: l;
	return l;
}

secless(a, b: string): int
{
	(x, nil) := str->toint(a, 10);
	(y, nil) := str->toint(b, 10);
	if(x != y)
		return x < y;
	return a < b;
}

rev(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

isdir(path: string): int
{
	(ok, d) := sys->stat(path);
	return ok >= 0 && (d.mode & Sys->DMDIR) != 0;
}

isfile(path: string): int
{
	(ok, d) := sys->stat(path);
	return ok >= 0 && (d.mode & Sys->DMDIR) == 0;
}

#
# Keys.  The entry's are Tk's (tk->keyboard repaints after each); the
# page's are done here, and every change made with tk->cmd alone is
# followed by "update", or it is not shown until something else paints.
#

key(k: int)
{
	inentry := cmd("focus") == ".bar.e";
	case k {
	'q' & 16r1f =>
		action("quit");
		return;
	'f' & 16r1f =>
		action("find");
		return;
	'g' & 16r1f =>
		action("next");
		return;
	'l' & 16r1f =>
		cmd("focus .bar.e; .bar.e selection range 0 end; update");
		return;
	Kesc =>
		cmd("focus .view.t; .view.t tag remove sel 1.0 end; update");
		return;
	}
	if(inentry){
		tk->keyboard(top, k);
		return;
	}
	case k {
	'c' & 16r1f =>		action("copy");
	'a' & 16r1f =>		action("selectall");
	Keyboard->Up =>		scroll("scroll -1 units");
	Keyboard->Down =>	scroll("scroll 1 units");
	Keyboard->Pgup =>	scroll("scroll -1 pages");
	Keyboard->Pgdown or ' ' =>	scroll("scroll 1 pages");
	Keyboard->Home =>	scroll("moveto 0");
	Keyboard->End =>	scroll("moveto 1");
	Kbs or Keyboard->Left =>	action("back");
	Keyboard->Right =>	action("forward");
	* =>
		# typed at the page: it is for the entry
		if(k > ' ' && k != 16r7f && (k < Keyboard->Spec || k > Keyboard->Specend)){
			toentry("");
			tk->keyboard(top, k);
		}
	}
}

scroll(how: string)
{
	cmd(".view.t yview " + how + "; update");
	changed();
}

# the entry holding s, ready to be typed in
toentry(s: string)
{
	cmd(".bar.e delete 0 end");
	cmd(".bar.e insert 0 " + tk->quote(s));
	cmd(".bar.e icursor end; focus .bar.e; update");
}

#
# What Tk sends: buttons, the menu, the entry, the pointer in the page
#

action(a: string)
{
	(n, f) := sys->tokenize(a, " ");
	if(n == 0)
		return;
	case hd f {
	"hover" =>
		if(n == 3)
			over(linkat(hd tl f, hd tl tl f));
		else
			over(nil);
		return;
	"back" =>	move(-1);
	"forward" =>	move(1);
	"find" =>	toentry("/");
	"next" =>
		if(findpat == "")
			toentry("/");
		else
			find();
	"copy" =>
		if(cmd(".view.t tag ranges sel") != "")
			tkclient->snarfput(cmd(".view.t get sel.first sel.last"));
	"selectall" =>
		cmd(".view.t tag add sel 1.0 end");
	"quit" =>
		tkclient->wmctl(top, "exit");
	"enter" =>
		enter(cmd(".bar.e get"));
	"menu" =>
		if(n == 3)
			cmd(".ctx post " + hd tl f + " " + hd tl tl f);
	"click" =>
		# a click on a link follows it; the end of a drag selects
		if(n == 3 && cmd(".view.t tag ranges sel") == "" && (l := linkat(hd tl f, hd tl tl f)) != nil)
			follow(l);
	"look" =>
		if(n == 3)
			look(hd tl f, hd tl tl f);
	"resized" =>
		resized();
	}
	cmd("update");
}

# The pointer is over the link l (nil: none): the hand, and where it
# leads in the status line.
over(l: string)
{
	if(l == hover)
		return;
	if(l != nil && hover == nil)
		tkclient->wmctl(top, HANDCURSOR);
	else if(l == nil)
		tkclient->wmctl(top, "cursor");
	hover = l;
	if(l == nil)
		status(title);
	else if(isurl(l) || l[0] == '/')
		status(l);
	else{
		(nil, w) := sys->tokenize(l, " ");	# "1 sh" is sh(1)
		status(hd tl w + "(" + hd w + ")");
	}
	cmd("update");
}

# The window has another shape; if another width, the page is set
# again for it, where it was.
resized()
{
	if(hpos < 0 || textwidth() == pagew)
		return;
	leave();
	show();
}

# what was typed in the entry
enter(s: string)
{
	while(s != "" && (s[0] == ' ' || s[0] == '\t'))
		s = s[1:];
	if(s == "")
		return;
	if(s[0] == '/' || s[0] == '?'){
		if(len s > 1){
			findpat = s[1:];
			findback = s[0] == '?';
		}
		find();	# the entry keeps the keys: Enter again finds the next
		return;
	}
	cmd("focus .view.t");
	go(target(s));
}

# Find findpat from the last match on (from the top of a new page),
# going round at the end.
find()
{
	if(findpat == "")
		return;
	dir := "-forwards";
	from := findto;
	if(findback){
		dir = "-backwards";
		from = findfrom;
	}
	if(from == "")
		from = "1.0";
	cmd(".view.t tag remove match 1.0 end");
	at := cmd(".view.t search " + dir + " -nocase -- " + tk->quote(findpat) + " " + from);
	if(at == "" || at[0] == '!'){
		findfrom = findto = "";
		status(findpat + ": not found");
		return;
	}
	findfrom = at;
	findto = cmd(".view.t index {" + at + " + " + string len findpat + " chars}");
	cmd(".view.t tag add match " + findfrom + " " + findto);
	cmd(".view.t see " + at);
	status("Found: " + findpat + "   (Ctrl-G: next)");
	changed();
}

# where the reference at a point of the page leads, or nil
linkat(x, y: string): string
{
	(nil, tags) := sys->tokenize(cmd(".view.t tag names @" + x + "," + y), " ");
	for(; tags != nil; tags = tl tags){
		t := hd tags;
		if(len t > 1 && t[0] == 'L' && t[1] >= '0' && t[1] <= '9' && int t[1:] < nlinks)
			return dests[int t[1:]];
	}
	return nil;
}

# Button 3: the link under it is followed; otherwise the selection, if
# it is under the pointer, or the word is plumbed.
look(x, y: string)
{
	if((l := linkat(x, y)) != nil){
		follow(l);
		return;
	}
	at := cmd(".view.t index @" + x + "," + y);
	if(cmd(".view.t tag ranges sel") != "" &&
	   cmd(".view.t compare sel.first <= " + at) == "1" &&
	   cmd(".view.t compare sel.last >= " + at) == "1"){
		plumb(cmd(".view.t get sel.first sel.last"), "");
		return;
	}
	(nil, w) := sys->tokenize(at, ".");
	if(len w != 2)
		return;
	c := int hd tl w;
	line := cmd(".view.t get {" + at + " linestart} {" + at + " lineend}");
	if(c > len line)
		c = len line;
	for(i := c; i > 0 && !isspace(line[i-1]); i--)
		;
	for(j := c; j < len line && !isspace(line[j]); j++)
		;
	if(i < j)
		plumb(line[i:j], "click=" + string (c - i));
}

# Where a link leads: a page is shown here; a web address is the
# plumber's to open, in whatever its rules say shows one.
follow(l: string)
{
	if(isurl(l))
		plumb(l, "");
	else
		go(target(l));
}

plumb(text, attr: string)
{
	if(!plumbed){
		status("no plumber to open " + text);
		return;
	}
	msg := ref Msg("WmMan", "", "", "text", attr, array of byte text);
	if(msg.send() < 0)
		status(sys->sprint("cannot plumb %s: %r", text));
	else
		status("plumbed " + text);
}

#
# Its files, for Veltro's man tool (appfs(2)): ctl, state and view,
# posted as #sman/fs (tools9p mounts it at /mnt/man).  A read is made
# from what is shown now; a command is done when its write returns, a
# refused one is the write's error.
#

startfs()
{
	appfs = load Appfs Appfs->PATH;
	if(appfs == nil || appfs->init() != nil){
		appfs = nil;
		return;
	}
	e: string;
	(nil, tether, e) = appfs->serve("man", array[] of {"ctl", "state", "view"}, appreqs);
	if(e != nil){
		sys->fprint(stderr, "man: serve: %s\n", e);
		appfs = nil;
	}
}

# the page, or what is shown of it, changed
changed()
{
	if(appfs != nil)
		appfs->event("changed");
}

request(r: ref Appfs->Req)
{
	case r.file {
	"state" =>
		s := sys->sprint("page %s\nyview %s\n", title, cmd(".view.t yview"));
		if(findpat != "")
			s += "search " + findpat + "\n";
		r.reply <-= s;
	"view" =>
		# the text in the window
		r.reply <-= "Man page: " + title + "\n\n" + cmd(".view.t get @0,0 @0,100000");
	"ctl" =>
		if(r.data == nil)
			r.reply <-= "";
		else{
			e := ctl(r.data);
			if(e == nil && laying)
				waiting = r.reply;	# an open: answered when its page is set
			else
				r.reply <-= e;
		}
		cmd("update");
	* =>
		r.reply <-= nil;
	}
}

USAGE: con "usage: open [section] title | open path | back | forward | scroll up|down|top|bottom|line | find text";

# A command: nil when done, or why it was refused.  One that starts a
# layout is answered when the page is set, so a view read next is whole.
ctl(data: string): string
{
	(nil, f) := sys->tokenize(data, " \t\n");
	if(f == nil)
		return USAGE;
	verb := hd f;
	f = tl f;
	rest := "";
	for(l := f; l != nil; l = tl l)
		rest += " " + hd l;
	if(rest != "")
		rest = rest[1:];
	case verb {
	"open" =>
		if(f == nil)
			return "usage: open [section] title, or open path";
		h := target(rest);
		if(h.file && !isfile(h.what))
			return "no file " + h.what;
		if(!h.file && lookup(h.what) == nil)
			return "no manual page " + h.what;
		go(h);
	"back" =>
		if(hpos <= 0)
			return "nothing to go back to";
		move(-1);
	"forward" =>
		if(hpos >= nhist-1)
			return "nothing to go forward to";
		move(1);
	"scroll" =>
		case rest {
		"up" =>		scroll("scroll -1 pages");
		"down" =>	scroll("scroll 1 pages");
		"top" =>	scroll("moveto 0");
		"bottom" =>	scroll("moveto 1");
		* =>
			(n, nil) := str->toint(rest, 10);
			if(n <= 0)
				return "usage: scroll up|down|top|bottom|line";
			cmd(sys->sprint(".view.t see %d.0", n));
			changed();
		}
	"find" =>
		if(rest == "")
			return "usage: find text";
		findpat = rest;
		findback = 0;
		findfrom = findto = "";
		find();
	* =>
		return "unknown command " + verb + "\n" + USAGE;
	}
	return nil;
}

cmd(s: string): string
{
	e := tk->cmd(top, s);
	if(e != nil && e[0] == '!')
		sys->fprint(stderr, "man: tk error %s on '%s'\n", e, s);
	return e;
}
