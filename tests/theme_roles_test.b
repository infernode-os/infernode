implement ThemeRolesTest;

#
# The theme's roles (lucitheme(2)) as programs use them: each ground
# has the text that goes on it, and the pairs a program draws read.
#
#   ShippedContrast	every theme in /lib/lucifer/theme: each text role on
#			each ground it is drawn on at 4.5:1 (WCAG 2), each
#			mark and line at 3:1, a selection and a press seen
#			on their ground
#   GlendaPlan9		glenda does what Plan 9 does: menus inverted, text
#			selected on DDarkyellow, no hover, rio's borders
#   Derived		a theme that sets none of the interaction roles gets
#			them from the ones they used to borrow, with text
#			that reads
#   LongTheme		a key after the first 4K of a theme file is read
#			(by lucitheme and by Tk)
#   TkAgrees		Tk's widgets and menus take the same colours as
#			lucitheme gives, for every shipped theme and a theme
#			that leaves the roles to be derived
#   Readable		readable() and contrast()
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display: import draw;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include "lucitheme.m";
	lucitheme: Lucitheme;
	Theme: import lucitheme;

include "testing.m";
	testing: Testing;
	T: import testing;

ThemeRolesTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/theme_roles_test.b";
THEMEDIR: con "/lib/lucifer/theme/";

passed := 0;
failed := 0;
skipped := 0;

display: ref Display;
shipped: list of (string, string);	# name, contents, read before any bind

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>	;
	"fail:skip" =>	;
	* =>		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

hex(c: int): string
{
	return sys->sprint("%06X", (c >> 8) & 16rFFFFFF);
}

# the pair's contrast is at least min (times 100)
pair(t: ref T, name, what: string, fg, bg, min: int)
{
	c := lucitheme->contrast(fg, bg);
	t.assert(c >= min, sys->sprint("%s: %s %s on %s is %d.%02d:1, under %d.%02d:1",
		name, what, hex(fg), hex(bg), c/100, c%100, min/100, min%100));
}

# What programs draw, by role.  Text: 4.5:1.  Marks and lines: 3:1.
# Areas that must show (a selection, a press): seen at all.
testShippedContrast(t: ref T)
{
	if(shipped == nil)
		t.fatal("no theme found in " + THEMEDIR);
	for(l := shipped; l != nil; l = tl l){
		(name, nil) := hd l;
		th := lucitheme->loadtheme(name);
		if(!t.assert(th != nil, name + " loads"))
			continue;
		text := array[] of {
			("text", th.text, "bg", th.bg), ("text", th.text, "header", th.header),
			("text", th.text, "input", th.input), ("text", th.text, "human", th.human),
			("text", th.text, "veltro", th.veltro), ("text", th.text, "codebg", th.codebg),
			("text2", th.text2, "bg", th.bg), ("text2", th.text2, "header", th.header),
			("dim", th.dim, "bg", th.bg), ("dim", th.dim, "header", th.header),
			("dim", th.dim, "input", th.input), ("dim", th.dim, "editbg", th.editbg),
			("label", th.label, "bg", th.bg), ("label", th.label, "header", th.header),
			("accent", th.accent, "bg", th.bg), ("accent", th.accent, "header", th.header),
			("red", th.red, "bg", th.bg), ("green", th.green, "bg", th.bg),
			("yellow", th.yellow, "bg", th.bg), ("red", th.red, "header", th.header),
			("green", th.green, "header", th.header),
			("edittext", th.edittext, "editbg", th.editbg),
			("edittext", th.edittext, "codebg", th.codebg),
			("editstattext", th.editstattext, "editstatus", th.editstatus),
			("editunfocused", th.editunfocused, "editbg", th.editbg),
			("edithold", th.edithold, "editbg", th.editbg),
			("editlineno", th.editlineno, "editbg", th.editbg),
			("menutext", th.menutext, "menubg", th.menubg),
			("menuhilittext", th.menuhilittext, "menuhilit", th.menuhilit),
			("hovertext", th.hovertext, "hover", th.hover),
			("presstext", th.presstext, "press", th.press),
			("seltext", th.seltext, "selbg", th.selbg),
			("diagtext", th.diagtext, "diagbg", th.diagbg),
			("diagtext", th.diagtext, "diagnode", th.diagnode),
			("diagtext2", th.diagtext2, "diagnode", th.diagnode),
			("diagtext2", th.diagtext2, "diagbg", th.diagbg),
		};
		for(i := 0; i < len text; i++){
			(fgn, fg, bn, bg) := text[i];
			pair(t, name, fgn+" on "+bn, fg, bg, 450);
		}
		marks := array[] of {
			("cursor", th.cursor, "input", th.input),
			("cursor", th.cursor, "editbg", th.editbg),
			("editcursor", th.editcursor, "editbg", th.editbg),
			("accent", th.accent, "bg", th.bg),
			("progfg", th.progfg, "progbg", th.progbg),
			("editthumb", th.editthumb, "editscroll", th.editscroll),
			# chart series (matrix's line plot) and diagram strokes
			("pie0", th.pie0, "diagbg", th.diagbg),
			("pie1", th.pie1, "bg", th.bg), ("pie2", th.pie2, "bg", th.bg),
			("pie3", th.pie3, "bg", th.bg),
		};
		for(i = 0; i < len marks; i++){
			(fgn, fg, bn, bg) := marks[i];
			pair(t, name, fgn+" on "+bn, fg, bg, 300);
		}
		seen := array[] of {
			("selbg", th.selbg, "editbg", th.editbg), ("selbg", th.selbg, "bg", th.bg),
			("menuhilit", th.menuhilit, "menubg", th.menubg), ("press", th.press, "bg", th.bg),
		};
		for(i = 0; i < len seen; i++){
			(fgn, fg, bn, bg) := seen[i];
			pair(t, name, fgn+" against "+bn, fg, bg, 115);
		}
	}
}

testGlendaPlan9(t: ref T)
{
	th := lucitheme->loadtheme("glenda");
	if(!t.assert(th != nil, "glenda is installed"))
		return;
	# acme's body and tag, menuhit.c's menu
	t.asserteq(th.editbg, int 16rFFFFEAFF, "body: Paleyellow over White");
	t.asserteq(th.header, int 16rEAFFFFFF, "tag: Palebluegreen over White");
	t.asserteq(th.menubg, int 16rEAFFEAFF, "menu: Palegreen over White");
	# the menu inverts: its highlighted item's text is the menu's ground
	t.asserteq(th.menuhilittext, th.menubg, "a menu's chosen item: htext = back");
	t.assert(lucitheme->contrast(th.menuhilit, th.menubg) >= 450, "the highlight is dark, as DDarkgreen");
	# text selected stays black on acme's selection
	t.asserteq(th.selbg, int 16rEEEE9EFF, "selection: DDarkyellow");
	t.asserteq(th.seltext, th.text, "selected text keeps its colour");
	# nothing under a pointer that does not press; a press as a menu's choice
	t.asserteq(th.hover, th.bg, "no hover");
	t.asserteq(th.press, th.menuhilit, "a press shows as a menu's choice");
	t.asserteq(th.presstext, th.menuhilittext, "with the menu's inverted text");
	# rio's borders and desktop, the tick the text's colour
	t.asserteq(th.windowborder, int 16r55AAAAFF, "the window with the keyboard: DGreygreen");
	t.asserteq(th.windowborderdim, int 16r9EEEEEFF, "the rest: DPalegreygreen");
	t.asserteq(th.desktop, int 16r777777FF, "rio's background");
	t.asserteq(th.cursor, th.text, "the tick is the text's colour");
	# no blue fill: the accent is DMedblue, rio's hold and acme's mark
	t.asserteq(th.accent, int 16r000099FF, "accent: DMedblue");
}

# a theme with none of the interaction roles, in a name space of its own
derivedtheme(name, data: string, c: chan of ref Theme)
{
	sys->pctl(Sys->FORKNS, nil);
	dir := sys->sprint("/tmp/theme_roles_test.%d", sys->pctl(0, nil));
	sys->create(dir, Sys->OREAD, Sys->DMDIR|8r755);
	writefile(dir + "/current", name);
	writefile(dir + "/" + name, data);
	if(sys->bind(dir, THEMEDIR, Sys->MREPL) < 0){
		c <-= nil;
		return;
	}
	c <-= lucitheme->gettheme();
	sys->remove(dir + "/" + name);
	sys->remove(dir + "/current");
	sys->remove(dir);
}

loadfrom(name, data: string): ref Theme
{
	c := chan of ref Theme;
	spawn derivedtheme(name, data, c);
	return <-c;
}

testDerived(t: ref T)
{
	# an old theme: a light ground, a dark menu highlight under dark
	# menu text (the case that put black on dark green), no new roles
	th := loadfrom("oldone",
		"bg FFFFEA\ntext 000000\naccent 005DBB\nmenubg EAFFEA\n" +
		"menutext 000000\nmenuhilit 222222\nwindowborder 8888CC\n");
	if(!t.assert(th != nil, "the probe set up its name space"))
		return;
	t.asserteq(th.menuhilittext, int 16rFFFFFFFF, "dark text on a dark highlight is made white");
	t.asserteq(th.hover, th.menuhilit, "hover is the menu highlight, as Tk took it");
	t.asserteq(th.hovertext, int 16rFFFFFFFF, "and its text reads");
	t.asserteq(th.press, th.hover, "press is hover");
	t.asserteq(th.selbg, th.accent, "selection is the accent, as Tk took it");
	t.asserteq(th.seltext, th.bg, "its text the ground, which reads on it");
	t.asserteq(th.windowborderdim, th.windowborder, "one border, as before");
	t.asserteq(th.desktop, int 16r777777FF, "rio's desktop");

	# a theme that sets them keeps them
	th = loadfrom("newone", "selbg 123456\nseltext ABCDEF\nhover 010203\n");
	if(t.assert(th != nil, "the probe set up its name space")){
		t.asserteq(th.selbg, int 16r123456FF, "selbg as set");
		t.asserteq(th.seltext, int 16rABCDEFFF, "seltext as set");
		t.asserteq(th.hover, int 16r010203FF, "hover as set");
	}
}

testLongTheme(t: ref T)
{
	pad := "";
	for(i := 0; i < 120; i++)
		pad += "# a comment line making the file longer than one read of 4K bytes\n";
	th := loadfrom("longone", pad + "accent 123456\n");
	if(!t.assert(th != nil, "the probe set up its name space"))
		return;
	t.asserteq(th.accent, int 16r123456FF, "a key past 4K is read");
	if(display == nil){
		t.skip("no display for Tk");
		return;
	}
	c := chan of string;
	spawn tkprobe("longone", pad + "accent 123456\n", ".c cget -selectcolor", c);
	t.assertseq(<-c, "#123456ff", "and by Tk");
}

# a Tk command's answer for a check button in a toplevel made with the
# named theme current, in a name space of its own
tkprobe(name, data, q: string, c: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	dir := sys->sprint("/tmp/theme_roles_tk.%d", sys->pctl(0, nil));
	sys->create(dir, Sys->OREAD, Sys->DMDIR|8r755);
	writefile(dir + "/current", name);
	writefile(dir + "/" + name, data);
	if(sys->bind(dir, THEMEDIR, Sys->MREPL) < 0){
		c <-= "no bind";
		return;
	}
	top := tk->toplevel(display, "");
	tk->cmd(top, "checkbutton .c -text x; button .b -text y; menu .m; .m add command -label z");
	c <-= tk->cmd(top, q);
	sys->remove(dir + "/" + name);
	sys->remove(dir + "/current");
	sys->remove(dir);
}

tkcol(c: int): string
{
	return sys->sprint("#%.8ux", c);
}

testTkAgrees(t: ref T)
{
	if(display == nil){
		t.skip("no display for Tk");
		return;
	}
	themes := shipped;
	themes = ("oldone", "bg FFFFEA\ntext 000000\naccent 005DBB\nmenuhilit 222222\nmenutext 000000\n") :: themes;
	for(l := themes; l != nil; l = tl l){
		(name, data) := hd l;
		th := loadfrom(name, data);
		if(!t.assert(th != nil, name + " loads"))
			continue;
		qs := array[] of {
			(".b cget -activebackground", th.hover, "a button's hover"),
			(".b cget -activeforeground", th.hovertext, "its text"),
			(".c cget -selectbackground", th.selbg, "a selection"),
			(".c cget -selectforeground", th.seltext, "its text"),
			(".c cget -selectcolor", th.accent, "a check mark"),
			(".m cget -background", th.menubg, "a menu"),
			(".m cget -foreground", th.menutext, "its text"),
			(".m cget -activebackground", th.menuhilit, "its highlighted item"),
			(".m cget -activeforeground", th.menuhilittext, "that item's text"),
			(".b cget -background", th.bg, "a button's ground"),
		};
		for(i := 0; i < len qs; i++){
			(q, want, what) := qs[i];
			c := chan of string;
			spawn tkprobe(name, data, q, c);
			t.assertseq(<-c, tkcol(want), name + ": " + what);
		}
	}
}

testReadable(t: ref T)
{
	black := int 16r000000FF;
	white := int 16rFFFFFFFF;
	t.asserteq(lucitheme->contrast(black, white), 2100, "black on white is 21:1");
	t.asserteq(lucitheme->contrast(white, white), 100, "a colour on itself is 1:1");
	t.asserteq(lucitheme->contrast(black, white), lucitheme->contrast(white, black), "either way round");
	t.asserteq(lucitheme->readable(black, white), black, "a colour that reads is kept");
	t.asserteq(lucitheme->readable(black, int 16r222222FF), white, "on a dark ground, white");
	t.asserteq(lucitheme->readable(white, int 16rEEEE9EFF), black, "on a pale one, black");
	t.asserteq(lucitheme->readable(int 16rEAFFEAFF, int 16r448844FF), black,
		"Plan 9's own inversion is under 4.5:1, so black");
}

writefile(path, s: string)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		return;
	b := array of byte s;
	sys->write(fd, b, len b);
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return s;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	lucitheme = load Lucitheme Lucitheme->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil || lucitheme == nil){
		sys->fprint(sys->fildes(2), "cannot load testing or lucitheme: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	# the shipped themes, read now: each probe binds over the directory
	for(l := lucitheme->themes(); l != nil; l = tl l)
		shipped = (hd l, readfile(THEMEDIR + hd l)) :: shipped;
	if(tk != nil)
		display = Display.allocate("");

	run("ShippedContrast", testShippedContrast);
	run("GlendaPlan9", testGlendaPlan9);
	run("Derived", testDerived);
	run("LongTheme", testLongTheme);
	run("TkAgrees", testTkAgrees);
	run("Readable", testReadable);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
