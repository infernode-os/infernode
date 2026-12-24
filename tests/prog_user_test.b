implement ProgUserTest;

#
# prog(3): a user who is not the host owner, among the host owner's Progs.
#
# The host owner starts services whose Progs become their callers
# (listen(1) after authenticating, runas(1)).  Such a Prog is the
# caller's, and may share a name space or a process group with Progs
# that are still the host owner's.  Two things in a ctl were the name
# space's and the group's, not the Prog's:
#
# - the mode of a Prog's files is its name space's.  The Prog's user
#   could set it, and so open every Prog there to "others": a caller
#   gave its own ctl mode 0666 and then opened, and killed, the ctl of
#   the listener's Progs.  Only the host owner adds permissions now;
#   anyone else can take them away, and is refused the rest.
# - killgrp and killtree killed the whole group or tree.  Written by
#   anyone but the host owner they kill the Progs of the ctl's Prog's
#   user and leave the others; a group or tree all of one user dies
#   as before (kill_escape_test), and the host owner's still kills all.
# - "exceptions propagate" (and notifyleader), by which one Prog's
#   exception ends its group's others, is refused to a user not the
#   host owner while the group holds another user's Progs.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

ProgUserTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/prog_user_test.b";

passed := 0;
failed := 0;
skipped := 0;

# What a test starts waits here once it has nothing to do.
quit: chan of int;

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
	dismiss();

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# Let go what a failed check left waiting, so that the emulator can exit.
dismiss()
{
	for(;;)
		alt {
		quit <-= 1 =>
			;
		* =>
			return;
		}
}

# Something a Prog is asked to do: the answer is "" or why it failed.
Req: adt {
	op:	string;		# open, wstat, write
	path:	string;
	mode:	int;		# open's mode, wstat's new mode
	msg:	string;		# write's text
	reply:	chan of string;
};

# A Prog started for a test: its pid, and where it is asked.
P: adt {
	pid:	int;
	reqs:	chan of ref Req;
};

become(user: string): string
{
	fd := sys->open("/dev/user", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open /dev/user: %r");
	if(sys->fprint(fd, "%s", user) < 0)
		return sys->sprint("write /dev/user: %r");
	return nil;
}

doreq(r: ref Req): string
{
	case r.op {
	"open" =>
		if(sys->open(r.path, r.mode) == nil)
			return sys->sprint("%r");
	"wstat" =>
		d := sys->nulldir;
		d.mode = r.mode;
		if(sys->wstat(r.path, d) < 0)
			return sys->sprint("%r");
	"write" =>
		fd := sys->open(r.path, Sys->OWRITE);
		if(fd == nil)
			return sys->sprint("open: %r");
		if(sys->fprint(fd, "%s", r.msg) < 0)
			return sys->sprint("%r");
	}
	return "";
}

serve(reqs: chan of ref Req)
{
	for(;;) alt {
	r := <-reqs =>
		r.reply <-= doreq(r);
	<-quit =>
		exit;
	}
}

# A Prog that takes flags to pctl, becomes user (nil: stays the host
# owner's), starts what kids names (each a user, in its group and name
# space as they then are) and serves.  Its own P is first in the list.
member(flags: int, user: string, kids: list of string, c: chan of (list of ref P, string))
{
	pid := sys->pctl(flags, nil);
	err: string;
	# children the host owner's are started before the user changes
	ps: list of ref P;
	for(l := kids; l != nil; l = tl l)
		if(hd l == nil) {
			kc := chan of (list of ref P, string);
			spawn member(0, nil, nil, kc);
			(kp, nil) := <-kc;
			ps = hd kp :: ps;
		}
	if(user != nil)
		err = become(user);
	for(l = kids; l != nil; l = tl l)
		if(hd l != nil) {
			kc := chan of (list of ref P, string);
			if(hd l == user)
				spawn member(0, nil, nil, kc);	# inherits the user
			else
				spawn member(0, hd l, nil, kc);	# refused unless we are the host owner
			(kp, kerr) := <-kc;
			if(kerr != nil && err == nil)
				err = kerr;
			ps = hd kp :: ps;
		}
	reqs := chan of ref Req;
	rev: list of ref P;
	for(; ps != nil; ps = tl ps)
		rev = hd ps :: rev;
	c <-= (ref P(pid, reqs) :: rev, err);
	serve(reqs);
}

start(t: ref T, flags: int, user: string, kids: list of string): list of ref P
{
	c := chan of (list of ref P, string);
	spawn member(flags, user, kids, c);
	(ps, err) := <-c;
	if(err != nil) {
		for(l := ps; l != nil; l = tl l)
			ctl((hd l).pid, "kill");
		t.fatal("a Prog could not become its user: " + err);
	}
	return ps;
}

ctlname(pid: int): string
{
	return sys->sprint("/prog/%d/ctl", pid);
}

# The user a Prog runs as (status's third field), nil if it is gone.
userof(pid: int): string
{
	fd := sys->open(sys->sprint("/prog/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	(nf, f) := sys->tokenize(string buf[0:n], " ");
	if(nf < 3)
		return nil;
	return hd tl tl f;
}

# 1 once the Prog is gone, 0 if it is still there after three seconds.
gone(pid: int): int
{
	for(i := 0; i < 300; i++) {
		(ok, nil) := sys->stat(sys->sprint("/prog/%d", pid));
		if(ok < 0)
			return 1;
		sys->sleep(10);
	}
	return 0;
}

# 1 if the Prog is still there a fifth of a second on.
stays(pid: int): int
{
	sys->sleep(200);
	(ok, nil) := sys->stat(sys->sprint("/prog/%d", pid));
	return ok >= 0;
}

ask(p: ref P, op, path: string, mode: int, msg: string): string
{
	r := ref Req(op, path, mode, msg, chan of string);
	p.reqs <-= r;
	return <-r.reply;
}

# Write msg to a Prog's ctl as the caller (the host owner).
ctl(pid: int, msg: string): string
{
	fd := sys->open(ctlname(pid), Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open: %r");
	if(sys->fprint(fd, "%s", msg) < 0)
		return sys->sprint("write: %r");
	return "";
}

killall(ps: list of ref P)
{
	for(; ps != nil; ps = tl ps)
		ctl((hd ps).pid, "kill");
}

nth(ps: list of ref P, n: int): ref P
{
	for(; n > 0; n--)
		ps = tl ps;
	return hd ps;
}

# A caller's Prog in the listener's name space cannot open it to others.
testWidenRefused(t: ref T)
{
	# a name space of its own, shared by a Prog of the host owner's and alice's
	ps := start(t, Sys->FORKNS, nil, nil :: "alice" :: nil);
	owner := nth(ps, 1);
	alice := nth(ps, 2);
	t.assertseq(userof(alice.pid), "alice", "the caller's Prog is alice's");
	t.assertsne(userof(owner.pid), "alice", "the other is the host owner's");

	t.assertseq(ask(alice, "open", ctlname(owner.pid), Sys->OWRITE, nil), "permission denied",
		"alice is refused the ctl of the host owner's Prog");
	t.assertseq(ask(alice, "wstat", ctlname(alice.pid), 8r666, nil), "permission denied",
		"and refused a mode of 0666 for her own ctl: the mode is the name space's");
	t.assertseq(ask(alice, "open", ctlname(owner.pid), Sys->OWRITE, nil), "permission denied",
		"so she is still refused the host owner's ctl");
	t.assertseq(ask(alice, "write", ctlname(owner.pid), 0, "kill"), "open: permission denied",
		"and cannot kill it");
	t.assert(stays(owner.pid), "the host owner's Prog is still there");
	t.assertseq(ask(alice, "open", ctlname(alice.pid), Sys->OWRITE, nil), "",
		"alice opens her own ctl as before");
	killall(ps);
}

# Anyone may take permissions away; only the host owner gives them back.
testNarrow(t: ref T)
{
	ps := start(t, Sys->FORKNS, "alice", nil);
	alice := hd ps;
	bob := hd start(t, Sys->FORKNS, "bob", nil);

	t.assertseq(ask(alice, "wstat", ctlname(alice.pid), 8r600, nil), "",
		"alice takes group's and others' permissions off her files");
	t.assertseq(ask(bob, "open", sys->sprint("/prog/%d/ns", alice.pid), Sys->OREAD, nil), "permission denied",
		"bob no longer reads her ns");
	t.assertseq(ask(alice, "wstat", ctlname(alice.pid), 8r600, nil), "",
		"the mode it has is no change");
	t.assertseq(ask(alice, "wstat", ctlname(alice.pid), 8r644, nil), "permission denied",
		"she cannot put them back");
	t.assertseq(ask(alice, "wstat", ctlname(alice.pid), 8r400, nil), "",
		"but can take more away");
	t.assertseq(ask(alice, "open", ctlname(alice.pid), Sys->OWRITE, nil), "permission denied",
		"and then cannot write her own ctl");

	d := sys->nulldir;
	d.mode = 8r666;
	t.assert(sys->wstat(ctlname(alice.pid), d) >= 0, sys->sprint("the host owner sets the mode to 0666: %r"));
	t.assertseq(ask(bob, "open", ctlname(alice.pid), Sys->OWRITE, nil), "",
		"and bob then opens alice's ctl: the mode the host owner gives is honoured");
	killall(bob :: ps);
}

testKill(t: ref T, msg: string, tree: int)
{
	# leader (host owner): NEWPGRP; kids: an owner's, two of alice's
	kids := nil :: "alice" :: "alice" :: nil;
	ps: list of ref P;
	subps: list of ref P;
	if(tree) {
		# the leader also starts a group below (treeleader)
		c := chan of (list of ref P, list of ref P, string);
		spawn treeleader(kids, c);
		err: string;
		(ps, subps, err) = <-c;
		if(err != nil) {
			killall(ps);
			killall(subps);
			t.fatal("could not start the tree: " + err);
		}
	} else
		ps = start(t, Sys->NEWPGRP|Sys->FORKNS, nil, kids);
	leader := nth(ps, 0);
	owner := nth(ps, 1);
	a1 := nth(ps, 2);
	a2 := nth(ps, 3);
	t.assertseq(userof(a1.pid), "alice", "the group holds a Prog of alice's");
	t.assertseq(userof(a2.pid), "alice", "and another");
	t.assertsne(userof(owner.pid), "alice", "and one of the host owner's");

	t.assertseq(ask(a2, "write", ctlname(a1.pid), 0, msg), "",
		"alice writes " + msg + " to the ctl of a Prog of hers");
	t.assert(gone(a1.pid), "that Prog is gone");
	if(tree)
		t.assert(gone(nth(subps, 1).pid), "and alice's Prog in the group below");
	t.assert(stays(owner.pid), "the host owner's Prog in the group is still there");
	t.assert(stays(leader.pid), "and the group's leader");
	if(tree)
		t.assert(stays(nth(subps, 0).pid), "and the host owner's leader of the group below");
	t.assert(stays(a2.pid), "the writer is left, as a Prog's own " + msg + " leaves it");
	t.assertseq(ask(owner, "open", ctlname(leader.pid), Sys->OWRITE, nil), "",
		"the host owner's Progs go on working");

	t.assertseq(ctl(a2.pid, msg), "", "the host owner writes " + msg + " to the ctl of alice's other Prog");
	t.assert(gone(a2.pid), "it is gone");
	t.assert(gone(owner.pid) && gone(leader.pid), "and the host owner's Progs of the group with it");
	if(tree)
		t.assert(gone(nth(subps, 0).pid), "and the group below");
	killall(ps);
	killall(subps);
}

# The leader of a mixed group that also has a group below it: one of
# the host owner's Progs there, which starts one of alice's.
treeleader(kids: list of string, c: chan of (list of ref P, list of ref P, string))
{
	pid := sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);
	sc := chan of (list of ref P, string);
	spawn member(Sys->NEWPGRP, nil, "alice" :: nil, sc);
	(subps, serr) := <-sc;
	kc := chan of (list of ref P, string);
	spawn member(0, nil, kids, kc);
	(ps, err) := <-kc;
	if(err == nil)
		err = serr;
	# this Prog is the leader; the member started for the kids is one more of the host owner's
	reqs := chan of ref Req;
	c <-= (ref P(pid, reqs) :: tl ps, subps, err);
	serve(reqs);
}

testKillgrpMixed(t: ref T)
{
	testKill(t, "killgrp", 0);
}

testKilltreeMixed(t: ref T)
{
	testKill(t, "killtree", 1);
}

# A group all of one user dies whole by that user's killgrp, as before.
testKillgrpOwn(t: ref T)
{
	for(i := 0; i < 2; i++) {
		msg := "killgrp";
		if(i)
			msg = "killtree";
		ps := start(t, Sys->NEWPGRP|Sys->FORKNS, "alice", "alice" :: "alice" :: nil);
		for(l := ps; l != nil; l = tl l)
			t.assertseq(userof((hd l).pid), "alice", "every Prog of the group is alice's");
		w := nth(ps, 2);
		t.assertseq(ask(w, "write", ctlname((hd ps).pid), 0, msg), "", "alice writes " + msg + " to its leader's ctl");
		t.assert(gone((hd ps).pid) && gone(nth(ps, 1).pid), "the group's others are gone");
		t.assert(stays(w.pid), "the writer is left");
		killall(ps);
		t.assert(gone(w.pid), "and is stopped by the host owner");
	}
}

# One Prog's exception ends its group's others once the leader says so:
# not said by alice for a group with the host owner's Progs in it.
testExceptions(t: ref T)
{
	# the leader starts one of the host owner's, then becomes alice
	ps := start(t, Sys->NEWPGRP|Sys->FORKNS, "alice", nil :: nil);
	leader := hd ps;
	owner := nth(ps, 1);
	t.assertseq(userof(leader.pid), "alice", "the group's leader is alice's");
	t.assertsne(userof(owner.pid), "alice", "and the group holds a Prog of the host owner's");
	t.assertseq(ask(leader, "write", ctlname(leader.pid), 0, "exceptions propagate"), "permission denied",
		"alice is refused exceptions propagate for the group");
	t.assertseq(ask(leader, "write", ctlname(leader.pid), 0, "exceptions notifyleader"), "permission denied",
		"and notifyleader");
	killall(ps);

	ps = start(t, Sys->NEWPGRP|Sys->FORKNS, "alice", "alice" :: nil);
	t.assertseq(ask(hd ps, "write", ctlname((hd ps).pid), 0, "exceptions propagate"), "",
		"for a group all her own she sets it as before");
	# with propagate a kill is an exception too (prog(3)): the
	# console says [ProgUserTest] Broken: "killed" here
	ctl((hd ps).pid, "killgrp");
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
	quit = chan of int;
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("WidenRefused", testWidenRefused);
	run("Narrow", testNarrow);
	run("KillgrpMixed", testKillgrpMixed);
	run("KilltreeMixed", testKilltreeMixed);
	run("KillOwn", testKillgrpOwn);
	run("Exceptions", testExceptions);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
