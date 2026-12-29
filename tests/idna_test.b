implement IdnaTest;

#
# idna(2) and unorm(2): host names in any script as the DNS has them.
# Known answers from Unicode's IdnaTestV2 and web-platform-tests'
# toascii, names that are none refused, and names of random characters
# answered without an exception, the answer its own answer.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "idna.m";
	idna: Idna;
include "unorm.m";
	unorm: Unorm;

IdnaTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/idna_test.b";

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

testNames(t: ref T)
{
	l := array[] of {
		("Example.COM", "example.com"),
		("xn--a", "xn--a"),	# (ASCII is not looked at)
		("München.de", "xn--mnchen-3ya.de"),
		("Faß.de", "xn--fa-hia.de"),	# (not ss: nontransitional)
		("FAẞ.de", "xn--fa-hia.de"),
		("βόλος.com", "xn--nxasmm1c.com"),
		("ΒΌΛΟΣ.com", "xn--nxasmq6b.com"),	# (a capital has no final form)
		("日本語。ＪＰ", "xn--wgv71a119e.jp"),
		("a\u0300.\u05d0\u0308", "xn--0ca.xn--ssa73l"),
		("نامه\u200cای.com", "xn--mgba3gch31f060k.com"),
		("ශ්\u200dරී.com", "xn--10cl1a0b660p.com"),
		("Ü.xn--tda", "xn--tda.xn--tda"),
		("look\u00adout.net", "lookout.net"),
		("look\u206bout.net", "lookout.net"),
		("㎒.example", "mhz.example"),
		("ᾳ.gr", "xn--mxaq.gr"),
		("Ⴀ.ge", "xn--rkj.ge"),
		("𐐀.example", "xn--hj8c.example"),
		("한국.kr", "xn--3e0b707e.kr"),
	};
	for(i := 0; i < len l; i++) {
		(name, want) := l[i];
		(got, e) := idna->toascii(name);
		if(e != nil)
			got = "error: " + e;
		t.assertseq(got, want, name);
	}
}

testNone(t: ref T)
{
	l := array[] of {
		"a\u200cb", "é\u200db", "\u0300é", "look\u202eout.net", "é.xn--a", "é.xn--", "é.xn--tda!",
		"é.xn--zz\u00e9", "\ufffd.com", "a\u2488com", "\u0378.com", "\ue000.com",
		"\u05d0a.com", "0\u05d0.\u05d0", "\u0660\u05d0" + "1",
	};
	for(i := 0; i < len l; i++) {
		(got, e) := idna->toascii(l[i]);
		t.assert(got == nil && e != nil, "no host is " + l[i] + ", got " + got);
	}
	long := "é";
	while(len long < 5000)
		long += long;
	t.assertnotnil(idna->toascii(long).t1, "a label of thousands");
}

testRandom(t: ref T)
{
	blocks := array[] of {(16r61, 26), (16rc0, 64), (16r370, 100), (16r400, 200), (16r5d0, 27), (16r620, 80), (16r900, 120),
		(16r2000, 112), (16r3040, 90), (16r4e00, 500), (16rac00, 900), (16rfb00, 80), (16rff00, 100), (16r10400, 80), (16r1f600, 60)};
	seed := 7;
	n := 0;
	for(i := 0; i < 3000; i++) {
		s := "";
		for(k := 0; k < 2 + i % 9; k++) {
			seed = (seed * 16r5DEECE6 + 16rB) & 16r7FFFFFFF;
			(b, w) := blocks[(seed >> 8) % len blocks];
			s[len s] = b + (seed >> 14) % w;
		}
		(a, e) := idna->toascii(s);
		if(e != nil)
			continue;
		n++;
		(b, e2) := idna->toascii(a + ".é");	# (its encoded labels are looked at, beside one that is not)
		if(e2 != nil || b != a + ".xn--9ca") {
			t.error(sys->sprint("%s is %s, which is %s (%s)", s, a, b, e2));
			return;
		}
	}
	t.assert(n > 500, sys->sprint("%d of 3000 random names are names", n));
}

testNormal(t: ref T)
{
	form := array[] of {Unorm->NFC, Unorm->NFD, Unorm->NFKC, Unorm->NFKD};
	want := array[] of {"\u1e9b\u0323|각", "\u017f\u0323\u0307|\u1100\u1161\u11a8", "\u1e69|각", "s\u0323\u0307|\u1100\u1161\u11a8"};
	in := "\u1e9b\u0323|각";
	s := array[len in] of int;
	for(i := 0; i < len s; i++)
		s[i] = in[i];
	for(f := 0; f < len form; f++) {
		(r, e) := unorm->normalize(s, form[f]);
		t.assertnil(e, "read");
		got := "";
		for(i = 0; i < len r; i++)
			got[i] = r[i];
		t.assertseq(got, want[f], "form " + string f);
	}
	t.asserteq(unorm->ccc(16r94d), 9, "a virama's class");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	idna = load Idna Idna->PATH;
	unorm = load Unorm Unorm->PATH;
	if(idna == nil || unorm == nil) {
		sys->fprint(sys->fildes(2), "cannot load idna or unorm: %r\n");
		raise "fail:cannot load";
	}
	unorm->init();
	if((e := idna->init()) != nil) {
		sys->fprint(sys->fildes(2), "idna: %s\n", e);
		raise "fail:init";
	}
	run("Names", testNames);
	run("None", testNone);
	run("Random", testRandom);
	run("Normal", testNormal);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
