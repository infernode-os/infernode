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

include "nsconstruct.m";
	nsconstruct: NsConstruct;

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
	group, sig, suite, proto:	list of string;
	ns:	string;
	err:	string;
	began:	int;	# confined: the groups it began with
	undone:	int;	# confined: an unmount of /dis or / brought something back
};

look(v: ref View)
{
	v.group = names("/dis/lib/crypt/group");
	v.sig = names("/dis/lib/crypt/sig");
	v.suite = names("/dis/lib/crypt/suite");
	v.proto = names("/dis/lib/crypt/proto");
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

# What a confined program's name space is made as: an agent's own
# (restrictns) or one tool call's (restricttoolns, with exec).
Agent, Toolcall: con iota;

# In the core, confined as tools9p confines (no devices), a program
# does what would leave the core: the unmounts legacy(2) makes, an
# unmount of whatever is on the directory, a bind of the host's tree
# over it, legacy(2) itself; then unmounts /dis and the root, which
# would undo the confinement.  What it then sees of the directories
# is what it would speak.
confined(kind: int, r: chan of ref View)
{
	v := ref View;
	if(sys->pctl(Sys->FORKNS, nil) < 0) {
		v.err = sys->sprint("pctl FORKNS: %r");
		r <-= v;
		return;
	}
	done := chan of string;
	spawn runcore(done);
	if((v.err = <-done) != nil) {
		r <-= v;
		return;
	}
	tools := "read" :: "list" :: nil;
	if(kind == Toolcall)
		tools = "exec" :: nil;
	caps := ref NsConstruct->Capabilities(tools, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil, nil);
	if(kind == Toolcall) {
		# tools9p makes these before it confines a call
		for(d := "/tmp/veltro" :: "/tmp/veltro/.ns" :: nil; d != nil; d = tl d)
			sys->create(hd d, Sys->OREAD, Sys->DMDIR | 8r700);
		v.err = nsconstruct->restricttoolns(caps);
	} else
		v.err = nsconstruct->restrictns(caps);
	if(v.err == nil && sys->pctl(Sys->NODEVS, nil) < 0)
		v.err = sys->sprint("pctl NODEVS: %r");
	if(v.err != nil) {
		r <-= v;
		return;
	}
	G: con "/dis/lib/crypt/group";
	v.began = len names(G);
	said := sys->sprint("confined: %d groups", v.began);
	(nil, dirs) := sys->tokenize(Legacy->DIRS, " ");
	for(; dirs != nil; dirs = tl dirs) {
		d := Legacy->DIR + "/" + hd dirs;
		sys->unmount(Legacy->CORE + "/" + hd dirs, d);
		if(hd dirs == "group")
			said += sys->sprint("; after unmount of the core's: %d", len names(G));
		sys->unmount(nil, d);
		if(hd dirs == "group")
			said += sys->sprint("; after unmount of all: %d", len names(G));
		sys->bind("#U/dis/lib/crypt/" + hd dirs, d, Sys->MREPL);
		if(hd dirs == "group")
			said += sys->sprint("; after bind of #U's: %d", len names(G));
	}
	legacy := load Legacy Legacy->PATH;
	if(legacy != nil)
		legacy->bind();
	said += sys->sprint("; after legacy(2): %d", len names(G));
	sys->unmount(nil, "/dis");
	sys->unmount(nil, "/");
	v.undone = sys->stat("/dis/wm").t0 >= 0 || sys->stat("/mnt/crypt").t0 >= 0 || sys->stat("/usr/inferno").t0 >= 0;
	look(v);
	v.ns = said;
	r <-= v;
}

needconfined(t: ref T)
{
	if(sys->stat("/lib/sh/core").t0 < 0 || sys->stat("/mnt/crypt").t0 < 0)
		t.skip("no core to be confined in");
	if(nsconstruct == nil) {
		nsconstruct = load NsConstruct NsConstruct->PATH;
		if(nsconstruct == nil)
			t.skip(sys->sprint("no nsconstruct: %r"));
		nsconstruct->init();
	}
}

# A confined name space is made from the login's, core and all: an
# agent and a tool call begin in the core.  And unmounting /dis or the
# root gives back nothing of what the confinement took away.
testConfinedBeginsInCore(t: ref T)
{
	needconfined(t);
	r := chan of ref View;
	whats := array[] of {"an agent", "a tool call with exec"};
	for(k := Agent; k <= Toolcall; k++) {
		spawn confined(k, r);
		v := <-r;
		if(v.err != nil)
			t.fatal(whats[k] + ": " + v.err);
		t.log(whats[k] + ": " + v.ns);
		t.asserteq(v.began, 1, whats[k] + " begins with the core's one group");
		t.assert(!v.undone, whats[k] + ": unmounting /dis and / brings nothing back");
	}
}

# A confined program cannot leave the core: what an exception does to
# take the core off, and an unmount of the directory, leave it holding
# the core's pieces alone.
testConfinedStaysInCore(t: ref T)
{
	needconfined(t);
	# #1472: the legacy pieces are in the directory the core's view
	# covers, so an unmount of it shows them
	t.skip("a confined program's unmount of /dis/lib/crypt/group shows every group: #1472");
	r := chan of ref View;
	whats := array[] of {"an agent", "a tool call with exec"};
	for(k := Agent; k <= Toolcall; k++) {
		spawn confined(k, r);
		v := <-r;
		if(v.err != nil)
			t.fatal(whats[k] + ": " + v.err);
		t.log(whats[k] + ": " + v.ns);
		t.assert(len v.group == 1 && has(v.group, "secp384r1mlkem1024.dis"),
			sys->sprint("%s: its groups are still the core's (%d)", whats[k], len v.group));
		t.assert(len v.suite == 1 && has(v.suite, "aes-256-gcm-sha384.dis"),
			sys->sprint("%s: its suites are still the core's (%d)", whats[k], len v.suite));
		t.asserteq(len v.sig, 5, whats[k] + ": its signature schemes are still the core's five");
		t.asserteq(len v.proto, 0, whats[k] + ": and no foreign protocol");
	}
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
	run("ConfinedBeginsInCore", testConfinedBeginsInCore);
	run("ConfinedStaysInCore", testConfinedStaysInCore);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
