implement SexprsTest;

#
# sexprs(2): an expression keeps its bytes through every form it is written
# and read in, and input made to break the reader is refused.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";

include "sexprs.m";
	sexprs: Sexprs;
	Sexp: import sexprs;

include "testing.m";
	testing: Testing;
	T: import testing;

SexprsTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/sexprs_test.b";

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

hex(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%.2x", int a[i]);
	return s;
}

# what parse makes of s, as text; its tail after a |
parsed(s: string): string
{
	(e, rest, err) := Sexp.parse(s);
	if(err != nil)
		return "error: " + err;
	return e.text() + "|" + rest;
}

# each form, read back
kept(t: ref T, e: ref Sexp, what: string)
{
	(p, nil, perr) := Sexp.unpack(e.pack());
	t.assert(perr == nil && e.eq(p) && p.eq(e), what + ": packed " + perr);
	(x, rest, xerr) := Sexp.parse(e.text());
	t.assert(xerr == nil && e.eq(x) && rest == nil, what + ": as text " + e.text() + " " + xerr);
	(b, nil, berr) := Sexp.parse(e.b64text());
	t.assert(berr == nil && e.eq(b), what + ": in base 64 " + berr);
}

testForms(t: ref T)
{
	t.assertseq(parsed("(a \"b c\" 3:x y #6162# |YWI=|) tail"), "(a \"b c\" \"x y\" ab ab)| tail", "each form of string");
	t.assertseq(parsed("[text]a"), "[text]a|", "a display hint");
	t.assertseq(parsed("{KDE6YSk=}"), "(a)|", "base 64 transport");
}

# parse gave the tail from an offset in bytes taken as one in characters:
# "array bounds error" in whoever asked
testTail(t: ref T)
{
	t.assertseq(parsed("\"é日\" ü tail"), "\"\\xc3\\xa9\\xe6\\x97\\xa5\"| ü tail", "characters of several bytes");
	t.assertseq(parsed("\"é日"), "error: unclosed quoted string at offset 1", "and an error among them");
}

# a quoted string is bytes, as every string is
testBytes(t: ref T)
{
	(e, nil, nil) := Sexp.parse("\"é\"");
	t.assertseq(hex(e.asdata()), "c3a9", "é is its two bytes");
	t.assertseq(e.astext(), "é", "and its text é");
	(e, nil, nil) = Sexp.parse("\"\\xff\\376a\"");
	t.assertseq(hex(e.asdata()), "fffe61", "bytes that are not UTF-8");
	kept(t, e, "bytes that are not UTF-8");
	kept(t, ref Sexp.String("é日🚀 \u0001\"\\", nil), "text");
	kept(t, ref Sexp.String("x", "é b"), "a hint that is not ASCII");
	kept(t, ref Sexp.List(ref Sexp.String("é", nil) :: ref Sexp.Binary(array[] of {byte 0, byte 255}, "h") :: nil), "a list");
}

testEq(t: ref T)
{
	s := ref Sexp.String("ab", nil);
	b := ref Sexp.Binary(array of byte "ab", nil);
	t.assert(s.eq(b) && b.eq(s), "the same bytes are equal, text or not");
	t.assert(!s.eq(ref Sexp.Binary(array of byte "ac", nil)), "other bytes are not");
	t.assert(!s.eq(ref Sexp.Binary(array of byte "ab", "h")), "nor with another hint");
	t.assert(!s.eq(ref Sexp.List(nil)) && !(ref Sexp.List(nil)).eq(s), "nor a list");
}

refused(t: ref T, s, why, what: string)
{
	e := parsed(s);
	t.assert(len e >= 7 + len why && e[0:7+len why] == "error: " + why, what + ": " + e);
}

testRefused(t: ref T)
{
	a := array[200000] of {* => byte '('};
	refused(t, string a, "nested too deep", "200000 (");
	s := "";
	for(i := 0; i < 500; i++)
		s = "(" + s + ")";
	(e, nil, err) := Sexp.parse(s);
	t.assert(e != nil && err == nil, "500 lists, one in another: " + err);
	s = "(";
	for(i = 0; i < 2000; i++)
		s += "(a)";
	(e, nil, err) = Sexp.parse(s + ")");
	t.assert(e != nil && err == nil, "2000 side by side: " + err);
	refused(t, "4294967298:ab", "implausible token length", "a length that wraps to 2");
	refused(t, "\"ab\\", "unclosed quoted string", "a string cut after its \\");
	refused(t, "(a", "unclosed '('", "a list cut short");
	refused(t, "5:ab", "missing bytes", "bytes cut short");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	sexprs = load Sexprs Sexprs->PATH;
	if(testing == nil || sexprs == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:cannot load modules";
	}
	testing->init();
	sexprs->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Forms", testForms);
	run("Tail", testTail);
	run("Bytes", testBytes);
	run("Eq", testEq);
	run("Refused", testRefused);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
