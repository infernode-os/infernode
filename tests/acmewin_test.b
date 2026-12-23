implement AcmewinTest;

#
# acmewin(2)'s events when the window goes: the program is sent each
# event once, and the proc that reads them ends.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";

include "acmewin.m";
	acmewin: Acmewin;
	Win, Event: import acmewin;

include "testing.m";
	testing: Testing;
	T: import testing;

AcmewinTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/acmewin_test.b";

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

slave(w: ref Win, c: chan of Event, pid: chan of int)
{
	pid <-= sys->pctl(0, nil);
	w.wslave(c);
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# the window closed after two commands: its event file at its end
testClosed(t: ref T)
{
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	w := ref Win;
	w.event = p[0];
	w.buf = array[512] of byte;
	c := chan of Event;
	pidc := chan of int;
	spawn slave(w, c, pidc);
	pid := <-pidc;
	sys->fprint(p[1], "Mx0 3 0 3 Get\nMx0 4 0 4 Post\n");
	p = nil;

	got := "";
	timeout := chan[1] of int;
	spawn timer(timeout, 1000);
	loop: for(;;) alt {
	e := <-c =>
		got += sys->sprint("%c%c %s;", e.c1, e.c2, string e.b[0:e.nb]);
	<-timeout =>
		break loop;
	}
	t.assertseq(got, "Mx Get;Mx Post;", "each command sent once");
	t.assert(sys->open(sys->sprint("/prog/%d/status", pid), Sys->OREAD) == nil,
		"the reading proc has ended");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	acmewin = load Acmewin Acmewin->PATH;
	if(testing == nil || acmewin == nil) {
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:cannot load modules";
	}
	testing->init();
	acmewin->init();

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Closed", testClosed);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
