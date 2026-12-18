implement LegacyTest;

#
# The core view (/lib/sh/core, as the login profile runs it) and an
# exception to it (legacy(2)): in a name space of the test's own, the
# core script leaves each of TLS's three directories holding CNSA's
# pieces alone; a process that calls Legacy->bind has every piece again
# and the process beside it still the core; and its /prog ns says which
# is which, as tests/host/crypto_state_test.sh reads it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "sh.m";

include "legacy.m";

include "testing.m";
	testing: Testing;
	T: import testing;

LegacyTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/legacy_test.b";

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

names(dir: string): list of string
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of string;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			l = d[i].name :: l;
	}
	return l;
}

has(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

nsof(pid: int): string
{
	fd := sys->open("/prog/" + string pid + "/ns", Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return s;
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

# What a process sees of the three directories, and its name space
View: adt {
	group, sig, suite:	list of string;
	ns:	string;
	err:	string;
};

look(v: ref View)
{
	v.group = names("/dis/lib/crypt/group");
	v.sig = names("/dis/lib/crypt/sig");
	v.suite = names("/dis/lib/crypt/suite");
	v.ns = nsof(sys->pctl(0, nil));
}

# An exception beside the core: the legacy pieces back, in this
# process alone
asexception(r: chan of ref View)
{
	v := ref View;
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil)
		v.err = sys->sprint("load Legacy: %r");
	else
		v.err = legacy->bind();
	if(v.err == nil)
		look(v);
	r <-= v;
}

runcore(done: chan of string)
{
	sh := load Command "/dis/sh.dis";
	if(sh == nil) {
		done <-= sys->sprint("load sh: %r");
		return;
	}
	# sh -c exits its process at the script's end, so it is not waited
	# for: the core view is, the script's last bind
	spawn shell(sh);
	for(i := 0; i < 100; i++) {
		if(len names("/dis/lib/crypt/suite") == 1 && nsof(sys->pctl(0, nil)) != nil &&
		   contains(nsof(sys->pctl(0, nil)), "/mnt/crypt/suite /dis/lib/crypt/suite")) {
			done <-= nil;
			return;
		}
		sys->sleep(50);
	}
	done <-= "the core script built no core view in 5 s";
}

shell(sh: Command)
{
	sh->init(nil, "sh" :: "-n" :: "-c" :: "load std; run /lib/sh/core" :: nil);	# -n: this name space, not a copy
}

# In a process of its own: the core script run in a forked name space,
# then what the core and an exception beside it each see
withcore(r: chan of (ref View, ref View))
{
	core := ref View;
	if(sys->pctl(Sys->FORKNS, nil) < 0)
		core.err = sys->sprint("pctl FORKNS: %r");
	else {
		# the script runs in a process sharing this name space, as the
		# login profile's binds are the login shell's
		done := chan of string;
		spawn runcore(done);
		core.err = <-done;
	}
	if(core.err != nil) {
		r <-= (core, nil);
		return;
	}
	look(core);
	ec := chan of ref View;
	spawn asexception(ec);
	x := <-ec;
	# the exception's change did not reach this process
	again := ref View;
	look(again);
	if(len again.group != len core.group)
		core.err = "the exception changed the core process's name space";
	r <-= (core, x);
}

testCoreAndException(t: ref T)
{
	if(sys->stat("/lib/sh/core").t0 < 0)
		t.skip("no /lib/sh/core");
	if(sys->stat("/mnt/crypt").t0 < 0)
		t.skip("no /mnt/crypt to mount the core on");
	r := chan of (ref View, ref View);
	spawn withcore(r);
	(core, x) := <-r;
	if(core.err != nil)
		t.fatal(core.err);

	t.assert(len core.group == 1 && has(core.group, "secp384r1mlkem1024.dis"),
		"the core's groups: SecP384r1MLKEM1024 alone");
	t.asserteq(len core.suite, 1, "the core's suites: one");
	t.assert(has(core.suite, "aes-256-gcm-sha384.dis"), "the core's suite: TLS_AES_256_GCM_SHA384");
	t.asserteq(len core.sig, 5, "the core's signature schemes: CNSA's five");
	for(l := core.sig; l != nil; l = tl l)
		t.assert(contains(hd l, "p384") || contains(hd l, "3072"), "a core scheme is P-384 or RSA-3072: " + hd l);
	t.assert(contains(core.ns, "/mnt/crypt/suite /dis/lib/crypt/suite"), "the core's ns says so: " + core.ns);

	if(x.err != nil)
		t.fatal("exception: " + x.err);
	t.assert(len x.group > 1 && has(x.group, "x25519mlkem768.dis"), "an exception has the legacy groups");
	t.assert(has(x.suite, "chacha20-poly1305-sha256.dis"), "and the legacy suites");
	t.assert(has(x.sig, "ecdsa-p256-sha256.dis"), "and the legacy schemes");
	t.assert(!contains(x.ns, "/mnt/crypt/suite /dis/lib/crypt/suite"), "an exception's ns has no core view: " + x.ns);
}

# With no core view (a name space the profile did not build) an
# exception changes nothing it can see
testNoCore(t: ref T)
{
	before := names("/dis/lib/crypt/group");
	r := chan of ref View;
	spawn asexception(r);
	x := <-r;
	if(x.err != nil)
		t.fatal(x.err);
	t.asserteq(len x.group, len before, "the same groups as beside it");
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

	run("CoreAndException", testCoreAndException);
	run("NoCore", testNoCore);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
