implement CsvTest;

#
# csv(2): lines read, and items written that read back as they were.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
include "csv.m";
	csv: CSV;
include "testing.m";
	testing: Testing;
	T: import testing;

CsvTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/csv_test.b";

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

# the lines of s, each item in <>, each line ended with a dot
lines(s: string): string
{
	b := bufio->sopen(s);
	r := "";
	while((l := csv->getline(b)) != nil){
		for(; l != nil; l = tl l)
			r += "<" + hd l + ">";
		r += ".";
	}
	return r;
}

testRead(t: ref T)
{
	t.assertseq(lines("a,b\nc\n"), "<a><b>.<c>.", "lines");
	t.assertseq(lines("a,b\r\nc\r\n"), "<a><b>.<c>.", "lines ended by a carriage return too");
	t.assertseq(lines("\"a,\"\"b\nc\",d"), "<a,\"b\nc><d>.", "a quoted item");
	t.assertseq(lines("\"a\r\nb\rc\",d\n"), "<a\r\nb\rc><d>.", "a carriage return in quotes is kept");
	t.assertseq(lines("a\n\"\""), "<a>.<>.", "a last line of one empty quoted item, with no newline");
	t.assertseq(lines("a\n\n"), "<a>.<>.", "an empty line");
	t.assertseq(lines(""), "", "nothing");
}

testQuote(t: ref T)
{
	for(l := "a" :: "" :: "a,b" :: "a\nb" :: "a\rb" :: "a\r" :: "\r\n" :: "\"" :: "a\"b,\r" :: nil; l != nil; l = tl l){
		s := hd l;
		t.assertseq(lines(csv->quote(s) + "," + csv->quote(s) + "\n"), "<" + s + "><" + s + ">.", sys->sprint("%q as it was", s));
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	bufio = load Bufio Bufio->PATH;
	csv = load CSV CSV->PATH;
	if(testing == nil || bufio == nil || csv == nil){
		sys->fprint(sys->fildes(2), "cannot load a module: %r\n");
		raise "fail:load";
	}
	csv->init(bufio);
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	run("Read", testRead);
	run("Quote", testQuote);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
