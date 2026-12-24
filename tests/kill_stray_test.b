implement KillStrayTest;

#
# kill_stray_test - a kill interrupts the Prog killed and no other.
#
# A Prog killed in a system call is interrupted by marking the host
# thread it waits in.  The mark could be made as the call returned, and
# was not taken off when the thread came back to the VM, so the next
# Prog to use that thread had "interrupted" from its next wait.
#
# Progs in a short sleep are killed as they wake, while others do
# nothing but wait: on a pipe, in a sleep.  None of those may be told it
# was interrupted.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

KillStrayTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/kill_stray_test.b";
Secs: con 8;
Nvictim: con 24;
Nwait: con 6;

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception e {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

victim(pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;)
		sys->sleep(1);
}

kill(pid: int)
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

# waits on a pipe and in a sleep, until told to stop
waiter(stop: chan of int, r: chan of string)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		r <-= sys->sprint("pipe: %r");
		return;
	}
	b := array[1] of byte;
	{
		for(;;){
			spawn writer(p[1]);
			if(sys->read(p[0], b, 1) != 1){
				r <-= sys->sprint("read: %r");
				return;
			}
			if(sys->sleep(1) < 0){
				r <-= "sleep: interrupted";
				return;
			}
			alt {
			<-stop =>
				r <-= nil;
				return;
			* =>
				;
			}
		}
	} exception e {
	"*" =>
		r <-= "exception: " + e;
	}
}

writer(fd: ref Sys->FD)
{
	sys->write(fd, array[1] of {* => byte 'x'}, 1);
}

testStray(t: ref T)
{
	stop := chan of int;
	r := chan[Nwait] of string;
	for(i := 0; i < Nwait; i++)
		spawn waiter(stop, r);
	pidc := chan of int;
	v := array[Nvictim] of int;
	end := sys->millisec() + Secs*1000;
	kills := 0;
	left := Nwait;
	while(left == Nwait && sys->millisec() - end < 0){
		for(i = 0; i < Nvictim; i++){
			spawn victim(pidc);
			v[i] = <-pidc;
		}
		sys->sleep(1);
		for(i = 0; i < Nvictim; i++)
			kill(v[i]);
		kills += Nvictim;
		alt {
		e := <-r =>
			t.error(sys->sprint("a Prog nobody killed, after %d kills: %s", kills, e));
			left--;
		* =>
			;
		}
	}
	while(left > 0)
		alt {
		stop <-= 1 =>
			;
		e := <-r =>
			left--;
			if(e != nil)
				t.error("a Prog nobody killed: " + e);
		}
	t.log(sys->sprint("%d kills", kills));
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Stray", testStray);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
