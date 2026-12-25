implement ShRescueTest;

#
# sh-std(1)'s rescue catches the exceptions its pattern matches, literally
# but for a * at its end, and no others.  It took every one, whatever the
# pattern said.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";

include "sh.m";
	sh: Sh;

include "testing.m";
	testing: Testing;
	T: import testing;

ShRescueTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/sh_rescue_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" or "fail:skip" =>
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

# what is left when the command is done: nil, or the exception that got out
sheval(cmd: string): string
{
	return sh->system(nil, "load std; " + cmd);
}

testMatch(t: ref T)
{
	t.assertnil(sheval("rescue bad {} {raise bad}"), "a name by itself");
	t.assertnil(sheval("rescue 'bad thing' {} {raise 'bad thing'}"), "a name with a blank");
	t.assertnil(sheval("rescue '*' {} {raise bad}"), "any by *");
	t.assertnil(sheval("rescue 'bad*' {} {raise 'bad thing'}"), "those that begin as the pattern does");
	t.assertnil(sheval("rescue 'bad*' {} {raise bad}"), "the pattern's own name");
	t.assertseq(sheval("rescue 'b*' {raise 'x'} {status ''}"), nil, "nothing raised, nothing rescued");
}

testNoMatch(t: ref T)
{
	t.assertseq(sheval("rescue bad {} {raise other}"), "other", "another name goes on out");
	t.assertseq(sheval("rescue bad {} {raise 'bad thing'}"), "bad thing", "a longer name does too");
	t.assertseq(sheval("rescue 'bad*' {} {raise ba}"), "ba", "a shorter one");
	t.assertseq(sheval("rescue '' {} {raise bad}"), "bad", "a pattern of nothing");
	t.assertnil(sheval("rescue other {} {rescue bad {} {raise other}}"), "to the next rescue that matches");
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
	sh = load Sh Sh->PATH;
	if(sh == nil)
		raise "fail:cannot load sh";

	run("Match", testMatch);
	run("NoMatch", testNoMatch);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
