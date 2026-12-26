implement WebMathmlTest;

#
# Unit tests for mathml(2), the arithmetic of MathML Core's layout: the
# operator dictionary, what stretches, and where a fraction's, a
# radical's and a script's parts go.  The layout tests of
# web-platform-tests (mathml/) check it through pages.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "outlinefont.m";
	outlinefont: OutlineFont;
	Face: import outlinefont;
include "web/mathml.m";
	mathml: Mathml;
	Font, Part, Whole: import mathml;

WebMathmlTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/web_mathml_test.b";
FACE: con "/fonts/ttf/dejavu/DejaVuSerif.ttf";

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

near(a, b: real): int
{
	d := a - b;
	return d < 0.01 && d > -0.01;
}

face(t: ref T): ref Face
{
	fd := sys->open(FACE, Sys->OREAD);
	if(fd == nil)
		t.skip(FACE + " is not here");
	(nil, d) := sys->fstat(fd);
	b := array[int d.length] of byte;
	if(sys->readn(fd, b, len b) != len b)
		t.fatal(FACE + ": short");
	(f, err) := outlinefont->open(b, "ttf");
	if(f == nil)
		t.fatal(FACE + ": " + err);
	return f;
}

part(w, asc, desc: real): ref Part
{
	return ref Part(w, asc, desc, 0.0, asc, desc, 0.0, 0.0);
}

testOperators(t: ref T)
{
	o := mathml->operator("(", Mathml->Prefix, 0);
	t.asserteq(o.props & (Mathml->Stretchy|Mathml->Symmetric), Mathml->Stretchy|Mathml->Symmetric, "( stretches about the axis");
	t.assert(o.up, "up and down");
	t.assert(near(o.lspace, 0.0) && near(o.rspace, 0.0), "with no space round it");
	o = mathml->operator("+", Mathml->Infix, 0);
	t.assert(near(o.lspace, 4.0/18.0) && near(o.rspace, 4.0/18.0), "+ between two has a medium space");
	o = mathml->operator("+", Mathml->Prefix, 0);
	t.assert(near(o.lspace, 0.0), "+ before one has none");
	o = mathml->operator("∑", Mathml->Prefix, 0);
	t.asserteq(o.props & (Mathml->Largeop|Mathml->Movable), Mathml->Largeop|Mathml->Movable, "a sum is large and its limits move");
	o = mathml->operator("→", Mathml->Infix, 0);
	t.assert(o.props & Mathml->Stretchy && !o.up, "an arrow stretches across");
	o = mathml->operator("(", Mathml->Infix, 0);
	t.assert(o.props & Mathml->Stretchy, "a form it has not: one it has");
	o = mathml->operator("no such", Mathml->Infix, 0);
	t.assert(near(o.lspace, 5.0/18.0) && o.props == 0, "one not in the dictionary: a thick space");
	mathml->operator("", Mathml->Postfix, 1);
}

testTarget(t: ref T)
{
	f := mathml->font(nil, 20.0, 10.0);	# the axis at 5
	(a, d) := mathml->target(f, 30.0, 10.0, 0.0, 1e9, 1);
	t.assert(near(a, 30.0) && near(d, 20.0), sys->sprint("about the axis: %g %g", a, d));
	(a, d) = mathml->target(f, 30.0, 10.0, 0.0, 1e9, 0);
	t.assert(near(a, 30.0) && near(d, 10.0), sys->sprint("as it is: %g %g", a, d));
	(a, d) = mathml->target(f, 30.0, 10.0, 0.0, 20.0, 1);
	t.assert(near(a + d, 20.0) && near(a - 5.0, d + 5.0), sys->sprint("no more than its maxsize: %g %g", a, d));
	(a, d) = mathml->target(f, 30.0, 10.0, 80.0, 20.0, 0);
	t.assert(near(a + d, 80.0), "minsize over maxsize");
	(a, d) = mathml->target(f, 0.0, 0.0, 8.0, 1e9, 0);
	t.assert(near(a + d, 8.0), "nothing to stretch to");
}

testFraction(t: ref T)
{
	f := mathml->font(nil, 18.0, 10.0);	# a rule of 1, the axis at 5
	(n, d) := (part(20.0, 10.0, 2.0), part(40.0, 8.0, 3.0));
	r := mathml->fraction(f, n, d, 1.0, 0, Mathml->Centre, Mathml->Left);
	t.assert(near(r.w, 40.0) && near(r.rw, 40.0) && near(r.rh, 1.0), "as wide as the wider, the bar too");
	t.assert(near(n.x, 10.0) && near(d.x, 0.0), "the numerator centred, the denominator left");
	t.assert(near(r.ry, -5.5), "the bar on the axis");
	t.assert(near(n.y + n.desc, r.ry - 1.0), "a gap over the bar");
	t.assert(near(d.y - d.asc, r.ry + 1.0 + 1.0), "and under it");
	t.assert(near(r.asc, n.asc - n.y) && near(r.desc, d.desc + d.y), "its height theirs");
	r = mathml->fraction(f, n, d, 0.0, 0, Mathml->Centre, Mathml->Right);
	t.assert(near(r.rh, 0.0), "no bar");
	t.assert(d.y - d.asc - (n.y + n.desc) >= 2.99, "the stack's gap kept");
}

testRadical(t: ref T)
{
	f := mathml->font(face(t), 20.0, 10.0);
	small := part(30.0, 12.0, 4.0);
	r := mathml->radical(f, small, nil, 0);
	t.assert(r.g != nil && r.g.w > 0.0, "a sign");
	t.assert(near(r.rx, small.x) && near(r.rw, 30.0), "the bar over the base");
	t.assert(small.x >= r.gx + r.g.w - 0.01, "the base after the sign");
	t.assert(r.asc > 12.0 && r.desc >= 4.0, "higher than the base");
	index := part(6.0, 5.0, 0.0);
	r2 := mathml->radical(f, small, index, 0);
	t.assert(r2.gx >= 0.0 && small.x >= r2.gx, "with an index before it");
	t.assert(index.y < 0.0, "which is raised");
}

testScripts(t: ref T)
{
	f := mathml->font(face(t), 20.0, 10.0);
	base := part(10.0, 10.0, 0.0);
	(sub, sup) := (part(5.0, 6.0, 2.0), part(7.0, 6.0, 0.0));
	r := mathml->scripts(f, base, array[] of {(sub, sup)}, nil, 0, 0);
	# (DejaVu Serif's table gives its subscripts no shift of their own)
	t.assert(sub.y >= 0.0 && sup.y < 0.0, sys->sprint("one below the baseline, one above: %g %g", sub.y, sup.y));
	t.assert(sub.y - sub.asc - (sup.y + sup.desc) >= 4.0 * f.k[Mathml->CRule] - 0.01, "a gap between them");
	t.assert(near(sub.x, 10.0) && near(sup.x, 10.0), "after the base");
	t.assert(r.w >= 17.0, "the wider of them counted");
	(sub, sup) = (part(5.0, 6.0, 2.0), nil);
	base.x = 0.0;
	r = mathml->scripts(f, base, nil, array[] of {(sub, sup)}, 0, 0);
	t.assert(sub.x < base.x && base.x >= 5.0, "a prescript before it");
	(u, o) := (part(30.0, 6.0, 2.0), part(4.0, 6.0, 2.0));
	r = mathml->underover(f, base, u, o, Mathml->Plain, 0, 0);
	t.assert(near(r.w, 30.0) && near(base.x, 10.0) && near(o.x, 13.0), "centred under and over");
	t.assert(u.y > 0.0 && o.y < 0.0, "in their places");
	f = mathml->font(nil, 20.0, 10.0);
	(sub, sup) = (part(5.0, 12.0, 2.0), nil);
	mathml->scripts(f, base, array[] of {(sub, sup)}, nil, 0, 0);
	t.assert(near(sub.y, 4.0), "a subscript's top no higher than four fifths of an x");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	outlinefont = load OutlineFont OutlineFont->PATH;
	mathml = load Mathml Mathml->PATH;
	if(testing == nil || outlinefont == nil || mathml == nil) {
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	outlinefont->init(nil);
	mathml->init(outlinefont);

	run("Operators", testOperators);
	run("Target", testTarget);
	run("Fraction", testFraction);
	run("Radical", testRadical);
	run("Scripts", testScripts);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
