implement SpokenTest;

#
# Tests for Spoken (module/spoken.m): what an agent wrote, as it is to
# be said -- Markdown's marks, a date, money, degrees, a web address --
# and that what is none of those is left alone.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "spoken.m";
	sp: Spoken;

include "testing.m";
	testing: Testing;
	T: import testing;

SpokenTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/spoken_test.b";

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

is(t: ref T, text, want: string)
{
	t.assertseq(sp->spoken(text), want, "\"" + text + "\"");
}

testPlain(t: ref T)
{
	is(t, "It is half past four.", "It is half past four.");
	is(t, "Call 555-1212 at 14:30, or 9:05 am.", "Call 555-1212 at 14:30, or 9:05 am.");
	is(t, "That costs $20 and 40% more.", "That costs $20 and 40% more.");
	is(t, "2 * 3 is 6, and a_b is a name.", "2 * 3 is 6, and a_b is a name.");
	is(t, "Version 1.2.3-4 of 12/11/2026.", "Version 1.2.3-4 of 12/11/2026.");
	is(t, "", "");
}

testMarkdown(t: ref T)
{
	is(t, "**Email:** use `mail` now.", "Email: use mail now.");
	is(t, "This is *very* good and __bold__.", "This is very good and bold.");
	is(t, "## Today\nTwo things", "Today. Two things");
	is(t, "You have:\n- lunch at one\n- the gym\n", "You have: lunch at one. the gym");
	is(t, "1. Lunch\n2. Gym", "1. Lunch. 2. Gym");
	is(t, "See [the page](https://example.com/a) today.", "See the page today.");
	is(t, "| Name | Time |\n|---|---|\n| Lunch | 13:00 |", "Name, Time. Lunch, 13:00");
	is(t, "> quoted\n\n---\nafter", "quoted. after");
	is(t, "an array[3] is not a link", "an array[3] is not a link");
}

testDates(t: ref T)
{
	is(t, "Today is 2026-12-11.", "Today is the 11th of December 2026.");
	is(t, "2026-01-01, 2026-02-02, 2026-03-03 and 2026-04-22", "the 1st of January 2026, the 2nd of February 2026, the 3rd of March 2026 and the 22nd of April 2026");
	is(t, "Due 2026-12-13T09:30.", "Due the 13th of December 2026 at 09:30.");
	is(t, "Not a date: 2026-13-01, 12026-12-11, 2026-12-111.", "Not a date: 2026-13-01, 12026-12-11, 2026-12-111.");
}

testMoney(t: ref T)
{
	is(t, "It costs £5.50 today.", "It costs 5 pounds 50 today.");
	is(t, "£1.00, £1.05 and £1,250.99.", "1 pound, 1 pound and 5 pence and 1250 pounds 99.");
	is(t, "$3.20 or €7.00", "3 dollars 20 or 7 euros");
	is(t, "£2.01, $2.01 and $2.05", "2 pounds and 1 penny, 2 dollars and 1 cent and 2 dollars and 5 cents");
	is(t, "£5 and $1.999", "£5 and $1.999");
}

testDegreesAndAddresses(t: ref T)
{
	is(t, "It is 21°C, or 70°F, a 90° turn.", "It is 21 degrees Celsius, or 70 degrees Fahrenheit, a 90 degrees turn.");
	is(t, "See https://www.example.com/a/b?c=1 for more.", "See example.com for more.");
	is(t, "It is at http://example.org.", "It is at example.org.");
	is(t, "(https://example.com/x), then", "(example.com), then");
	is(t, "the https of it", "the https of it");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	sp = load Spoken Spoken->PATH;
	if(testing == nil || sp == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Plain", testPlain);
	run("Markdown", testMarkdown);
	run("Dates", testDates);
	run("Money", testMoney);
	run("DegreesAndAddresses", testDegreesAndAddresses);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
