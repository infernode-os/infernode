implement WebDeclaredTest;

#
# Unit tests for what a CSS property's declaration says
# (module/web/declared.m), by the grammars of lib/web/properties: what is
# refused, what is taken written in its canonical form, a shorthand's
# longhands and the shorthand made of them again.  web-platform-tests'
# parsing/ directories check it at length through element.style.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "web/dom.m";
include "web/css.m";
	css: Css;
include "web/style.m";
	style: Style;
include "web/declared.m";
	decl: Declared;

WebDeclaredTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/web_declared_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# property, value, as it is written ("!": refused)
said := array[] of {
	("color", "RED", "red"),
	("color", "#12", "!"),
	("width", "10", "!"),
	("width", "0", "0px"),
	("width", "-1px", "!"),
	("width", "calc(1px + 2px)", "calc(3px)"),
	("margin", "1px 2px 1px 2px", "1px 2px"),
	("z-index", "1.5", "!"),
	("outline", "dashed thin", "thin dashed"),
	("columns", "auto auto", "auto"),
	("border-image", "none 100% / 1 / 0 stretch", "none"),
	("border-image", "1 / / 1px", "1 / / 1px"),
	("flex", "none", "0 0 auto"),
	("animation", "slide 1s", "1s slide"),
	("grid-template-rows", "subgrid repeat(auto-fill, [])", "subgrid repeat(auto-fill, [])"),
	("display", "nonsense", "!"),
};

testSaid(t: ref T)
{
	for(i := 0; i < len said; i++) {
		(p, v, w) := said[i];
		(ok, s, nil) := decl->declare(p, v);
		if(!ok)
			s = "!";
		t.assertseq(s, w, p + ": " + v);
	}
}

testLonghands(t: ref T)
{
	(ok, nil, l) := decl->declare("margin", "1px 2px 3px");
	t.assert(ok, "margin taken");
	s := "";
	for(; l != nil; l = tl l)
		s += (hd l).t0 + "=" + (hd l).t1 + " ";
	t.assertseq(s, "margin-top=1px margin-right=2px margin-bottom=3px margin-left=2px ", "its longhands");
	(ok, nil, l) = decl->declare("margin", "var(--a)");
	t.assert(ok && l != nil && (hd l).t1 == "", "a var()'s longhands have no text");
	t.assertnil(decl->name("no-such-property"), "no such property");
	t.assertseq(decl->name("WIDTH"), "width", "a name in capitals");
	t.assertseq(decl->name("--Mine"), "--Mine", "a custom property's name as it is");
}

# put together again from its longhands a shorthand is what it was
testAssemble(t: ref T)
{
	for(i := 0; i < len said; i++) {
		(p, v, nil) := said[i];
		(ok, s, l) := decl->declare(p, v);
		if(!ok || decl->longhands(p) == nil)
			continue;
		a := array[len l] of string;
		for(k := 0; l != nil; (k, l) = (k+1, tl l))
			a[k] = (hd l).t1;
		t.assertseq(decl->assemble(p, a), s, p + ": " + v + " put together");
	}
}

testInitial(t: ref T)
{
	n := 0;
	for(l := decl->names(); l != nil; l = tl l) {
		p := hd l;
		if(decl->longhands(p) != nil || p == "all")
			continue;
		n++;
		(v, nil) := decl->initial(p);
		if(v == nil)
			t.error(p + " has no initial value");
		else if(!(decl->declare(p, v)).t0)
			t.error(p + " does not take its own initial value, " + v);
	}
	t.assert(n > 400, "hundreds of properties");
	t.asserteq((decl->initial("color")).t1, 1, "color is inherited");
	t.asserteq((decl->initial("width")).t1, 0, "width is not");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	css = load Css Css->PATH;
	style = load Style Style->PATH;
	decl = load Declared Declared->PATH;
	if(testing == nil || css == nil || style == nil || decl == nil) {
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	css->init();
	style->init();
	if((e := decl->init(style, css)) != nil) {
		sys->fprint(sys->fildes(2), "declared: %s\n", e);
		raise "fail:init";
	}

	run("Said", testSaid);
	run("Longhands", testLonghands);
	run("Assemble", testAssemble);
	run("Initial", testInitial);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
