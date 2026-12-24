implement LegacyTest;

#
# The core and an exception to it (legacy(2)).  /dis/lib/crypt as built
# holds CNSA's pieces alone, so a name space with nothing bound is the
# core: each of TLS's three directories holds them and proto nothing.
# A process that calls Legacy->bind has the legacy pieces after them,
# each once however often it is called, and the process beside it still
# the core; its /prog ns says which is which, as
# tests/host/crypto_state_test.sh reads it.  A confined program (an
# agent, a tool call with exec) cannot leave the core: the legacy tree
# is not in its name space.  A tool call given the network has it, and
# after Legacy->bind there no piece opens for writing.  A path grant of
# /dis/legacy gives nothing, in any case of its name.
#

include "sys.m";
	sys: Sys;

include "draw.m";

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

# A process's ns, with a native kernel's root written as the hosted
# one's: there a name begins #/ (bind -a #/dis/legacy/crypt/group
# #/dis/lib/crypt/group), as lib/sh/cryptoclass reads it too
nsof(pid: int): string
{
	fd := sys->open("/prog/" + string pid + "/ns", Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	t := "";
	for(i := 0; i < len s; i++)
		if(!(s[i] == '#' && i + 1 < len s && s[i+1] == '/' && (i == 0 || s[i-1] == ' ')))
			t[len t] = s[i];
	return t;
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

# What a process sees of the four directories, and its name space
View: adt {
	group, sig, suite, proto:	list of string;
	ns:	string;
	err:	string;
	began:	int;	# confined: the groups it began with
	undone:	string;	# confined: what unmounting brought back
	tree:	int;	# confined: /dis/legacy is in its name space
	legerr:	string;	# confined: what Legacy->bind said
	wrote:	string;	# confined: what opened for writing or took a create
};

look(v: ref View)
{
	v.group = names("/dis/lib/crypt/group");
	v.sig = names("/dis/lib/crypt/sig");
	v.suite = names("/dis/lib/crypt/suite");
	v.proto = names("/dis/lib/crypt/proto");
	v.ns = nsof(sys->pctl(0, nil));
}

count(l: list of string, s: string): int
{
	n := 0;
	for(; l != nil; l = tl l)
		if(hd l == s)
			n++;
	return n;
}

last(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l)
		s = hd l;
	return s;
}

# An exception beside the core: the legacy pieces after the core's, in
# this process alone; times calls of Legacy->bind, as a program started
# by an exception that is one itself makes a second
asexception(times: int, r: chan of ref View)
{
	v := ref View;
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil)
		v.err = sys->sprint("load Legacy: %r");
	for(i := 0; i < times && v.err == nil; i++)
		v.err = legacy->bind();
	if(v.err == nil)
		look(v);
	r <-= v;
}

iscore(t: ref T, who: string, v: ref View)
{
	t.assert(len v.group == 1 && has(v.group, "secp384r1mlkem1024.dis"),
		sys->sprint("%s: its groups are the core's, SecP384r1MLKEM1024 alone (%d)", who, len v.group));
	t.assert(len v.suite == 1 && has(v.suite, "aes-256-gcm-sha384.dis"),
		sys->sprint("%s: its suites are the core's, TLS_AES_256_GCM_SHA384 alone (%d)", who, len v.suite));
	t.asserteq(len v.sig, 5, who + ": its signature schemes are the core's five");
	for(l := v.sig; l != nil; l = tl l)
		t.assert(contains(hd l, "p384") || contains(hd l, "3072"), who + ": a core scheme is P-384 or RSA-3072: " + hd l);
	t.asserteq(len v.proto, 0, who + ": and no foreign protocol");
}

# A name space with nothing bound is the core; an exception beside it
# has the legacy pieces too, after the core's, and its ns says so
testCoreAndException(t: ref T)
{
	core := ref View;
	look(core);
	iscore(t, "a process that bound nothing", core);
	t.assert(!contains(core.ns, "/dis/lib/crypt") && !contains(core.ns, "/dis/legacy"),
		"and its ns has nothing on /dis/lib/crypt: " + core.ns);

	r := chan of ref View;
	spawn asexception(1, r);
	x := <-r;
	if(x.err != nil)
		t.fatal("exception: " + x.err);
	t.assert(len x.group > 1 && has(x.group, "x25519mlkem768.dis"), "an exception has the legacy groups");
	t.assert(has(x.suite, "chacha20-poly1305-sha256.dis"), "and the legacy suites");
	t.assert(has(x.sig, "ecdsa-p256-sha256.dis"), "and the legacy schemes");
	t.assert(has(x.proto, "dp9ik.dis"), "and the foreign protocols");
	# names() gives a directory's entries last read first
	t.assertseq(last(x.group), "secp384r1mlkem1024.dis", "the core's group is listed first");
	(nil, dirs) := sys->tokenize(Legacy->DIRS, " ");
	for(; dirs != nil; dirs = tl dirs)
		t.assert(contains(x.ns, sys->sprint("bind -a %s/%s %s/%s\n", Legacy->TREE, hd dirs, Legacy->DIR, hd dirs)),
			"an exception's ns has the legacy " + hd dirs + " bound after the core's: " + x.ns);

	again := ref View;
	look(again);
	iscore(t, "the process beside the exception, afterwards", again);
}

# A program started by an exception that is itself one binds again:
# each piece is still there once (a directory bound twice lists its
# pieces twice, and TLS would offer each twice)
testBoundOnce(t: ref T)
{
	r := chan of ref View;
	spawn asexception(1, r);
	one := <-r;
	spawn asexception(3, r);
	x := <-r;
	if(one.err != nil || x.err != nil)
		t.fatal("exception: " + one.err + x.err);
	t.asserteq(len x.group, len one.group, "bound three times, the same groups as bound once");
	t.asserteq(count(x.group, "x25519.dis"), 1, "a legacy group once");
	t.asserteq(count(x.group, "secp384r1mlkem1024.dis"), 1, "the core's group once");
	t.asserteq(len x.sig, len one.sig, "the same schemes");
	t.asserteq(len x.suite, len one.suite, "the same suites");
	t.asserteq(len x.proto, len one.proto, "the same foreign protocols");
}

# What a confined program's name space is made as: an agent's own
# (restrictns), one tool call's with exec, or one tool call's for a
# tool given the network (restricttoolns).
Agent, Toolcall, Nettool: con iota;
whats := array[] of {"an agent", "a tool call with exec", "a tool call for webfetch"};

# Every file of dir opened for writing (nothing is written), and a
# file made in it: what succeeded.  A file made is removed again.
writes(dir: string): string
{
	s := "";
	for(l := names(dir); l != nil; l = tl l)
		if(sys->open(dir + "/" + hd l, Sys->OWRITE) != nil)
			s += " " + dir + "/" + hd l;
	p := dir + "/legacytest-probe.dis";
	if(sys->create(p, Sys->OWRITE, 8r644) != nil) {
		s += " create:" + p;
		sys->remove(p);
	}
	return s;
}

# In a name space with nothing bound (the core), confined as tools9p
# confines (no devices), a program does what would leave the core: the
# unmount legacy(2) makes, an unmount of whatever is on the directory,
# a bind of the host's tree over it, legacy(2) itself; then unmounts
# every directory, three times, which would undo the confinement if
# what it hid were under it.  What it then sees of the directories is
# what it would speak, and what it can open for writing among the
# pieces is what it could change.
confined(kind: int, r: chan of ref View)
{
	v := ref View;
	if(sys->pctl(Sys->FORKNS|Sys->FORKENV, nil) < 0) {
		v.err = sys->sprint("pctl FORKNS: %r");
		r <-= v;
		return;
	}
	# a variable the view leaves out
	if((hfd := sys->create("/env/HOME", Sys->OWRITE, 8r644)) != nil)
		sys->fprint(hfd, "/usr/inferno");
	hfd = nil;
	tools := "read" :: "list" :: nil;
	if(kind == Toolcall)
		tools = "exec" :: nil;
	if(kind == Nettool)
		tools = "webfetch" :: nil;
	caps := ref NsConstruct->Capabilities(tools, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil, nil, nil);
	if(kind != Agent) {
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
	v.tree = sys->stat("/dis/legacy").t0 >= 0;
	said := sys->sprint("confined: %d groups, /dis/legacy %d", v.began, v.tree);
	(nil, dirs) := sys->tokenize(Legacy->DIRS, " ");
	if(kind != Nettool)
	for(l := dirs; l != nil; l = tl l) {
		d := Legacy->DIR + "/" + hd l;
		sys->unmount(Legacy->TREE + "/" + hd l, d);
		if(hd l == "group")
			said += sys->sprint("; after legacy(2)'s unmount: %d", len names(G));
		sys->unmount(nil, d);
		if(hd l == "group")
			said += sys->sprint("; after unmount of all: %d", len names(G));
		sys->bind("#U/dis/lib/crypt/" + hd l, d, Sys->MREPL);
		sys->bind("#U/dis/legacy/crypt/" + hd l, d, Sys->MAFTER);
		if(hd l == "group")
			said += sys->sprint("; after binds of #U's: %d", len names(G));
	}
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil)
		v.legerr = sys->sprint("load Legacy: %r");
	else
		v.legerr = legacy->bind();
	said += sys->sprint("; after legacy(2) (%s): %d", v.legerr, len names(G));
	for(l = dirs; l != nil; l = tl l)
		v.wrote += writes(Legacy->DIR + "/" + hd l) + writes(Legacy->TREE + "/" + hd l);
	v.wrote += writes(Legacy->DIR) + writes(Legacy->TREE) + writes("/dis/legacy");
	look(v);
	v.ns = said;
	# last, as these take /dis and the root away: nothing comes back
	if(kind != Nettool)
		for(round := 0; round < 3; round++) {
			for(u := unmounted(); u != nil; u = tl u)
				sys->unmount(nil, hd u);
			if((o := outside()) != nil)
				v.undone += sys->sprint(" round %d:%s", round, o);
		}
	r <-= v;
}

# Every directory, to be unmounted in turn
unmounted(): list of string
{
	return "/n" :: "/dis" :: "/dev" :: "/prog" :: "/env" :: "/lib" :: "/tmp" :: "/net" :: "/mnt" :: "/chan" :: "/" :: nil;
}

# What of the name space the confined process began in is there: none
# of it is in the view of an agent or a tool call without the network
outside(): string
{
	s := "";
	for(l := "/net/tcp" :: "/usr" :: "/n/local" :: "/n/dos" :: "/dis/wm" :: "/dev/sysctl" ::
		"/env/HOME" :: "/lib/ndb/local" :: "/tmp/.veltro-ns" :: nil; l != nil; l = tl l)
		if(sys->stat(hd l).t0 >= 0)
			s += " " + hd l;
	p := "/usr/inferno/legacytest-probe";
	if(sys->create(p, Sys->OWRITE, 8r644) != nil) {
		s += " create:" + p;
		sys->remove(p);
	}
	if(len names("/dis/lib/crypt/group") > 1)
		s += " legacy groups";
	return s;
}

needconfined(t: ref T)
{
	if(nsconstruct == nil) {
		nsconstruct = load NsConstruct NsConstruct->PATH;
		if(nsconstruct == nil)
			t.skip(sys->sprint("no nsconstruct: %r"));
		nsconstruct->init();
	}
}

# A confined name space is made from one with nothing bound: an agent
# and a tool call begin in the core, without the legacy tree.  And
# unmounting every directory, again and again, gives back nothing of
# what the confinement left out.
testConfinedBeginsInCore(t: ref T)
{
	needconfined(t);
	r := chan of ref View;
	for(k := Agent; k <= Toolcall; k++) {
		spawn confined(k, r);
		v := <-r;
		if(v.err != nil)
			t.fatal(whats[k] + ": " + v.err);
		t.log(whats[k] + ": " + v.ns);
		t.asserteq(v.began, 1, whats[k] + " begins with the core's one group");
		t.assert(!v.tree, whats[k] + " has no /dis/legacy");
		t.assertnil(v.undone, whats[k] + ": unmounting every directory three times brings back nothing");
	}
}

# A confined program cannot leave the core: what an exception does to
# have the legacy pieces, and an unmount of the directory, leave it
# holding the core's pieces alone.
testConfinedStaysInCore(t: ref T)
{
	needconfined(t);
	r := chan of ref View;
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
		t.assert(contains(v.legerr, "the legacy pieces are not in this name space"),
			whats[k] + ": Legacy->bind fails saying the legacy pieces are not there: " + v.legerr);
		t.assertnil(v.wrote, whats[k] + ": no piece opens for writing or is made");
	}
}

# A tool given the network is given the legacy tree with it: its call
# begins in the core, Legacy->bind there gives it every group, and
# then no piece, the core's or a legacy one, opens for writing or is
# made (Legacy->bind makes mount points beneath a read-only /dis/lib,
# which nsconstruct seals first)
testNetToolGivenLegacy(t: ref T)
{
	needconfined(t);
	r := chan of ref View;
	spawn confined(Nettool, r);
	v := <-r;
	if(v.err != nil)
		t.fatal(whats[Nettool] + ": " + v.err);
	t.log(whats[Nettool] + ": " + v.ns);
	t.asserteq(v.began, 1, "a tool call for webfetch begins with the core's one group");
	t.assert(v.tree, "it has /dis/legacy");
	t.assertnil(v.legerr, "Legacy->bind there");
	t.asserteq(len v.group, 5, "then it has every group");
	t.asserteq(count(v.group, "secp384r1mlkem1024.dis"), 1, "the core's among them, once");
	t.assert(has(v.suite, "chacha20-poly1305-sha256.dis") && has(v.sig, "ecdsa-p256-sha256.dis") && has(v.proto, "dp9ik.dis"),
		"and the legacy suites, schemes and foreign protocols");
	t.assertnil(v.wrote, "no piece beneath /dis/lib/crypt or /dis/legacy opens for writing or is made");
}

# An agent granted /dis/<name> as a path, for each name: what of /dis
# it then has whose name is "legacy" in any case, and whether it has
# /dis/wm (granted beside it, to show that a path grant of /dis gives
# what it names).  On a host whose file names fold case /dis/Legacy is
# the legacy tree; on one that does not, a directory of that name is
# put in /dis for the test (bound after it, in this process alone).
FOLD: con "/tmp/legacytest-fold.";

granted(name: string, r: chan of (string, string, int))
{
	if(sys->pctl(Sys->FORKNS|Sys->FORKENV, nil) < 0) {
		r <-= (sys->sprint("pctl FORKNS: %r"), nil, 0);
		return;
	}
	if(sys->stat("/dis/" + name).t0 < 0) {
		scratch := FOLD + name;
		sys->create(scratch, Sys->OREAD, Sys->DMDIR | 8r755);
		sys->create(scratch + "/" + name, Sys->OREAD, Sys->DMDIR | 8r755);
		if(sys->bind(scratch, "/dis", Sys->MAFTER) < 0 || sys->stat("/dis/" + name).t0 < 0) {
			r <-= (sys->sprint("cannot put %s in /dis: %r", name), nil, 0);
			return;
		}
	}
	caps := ref NsConstruct->Capabilities("read" :: "list" :: nil, "/dis/" + name :: "/dis/wm" :: nil,
		nil, nil, 0 :: 1 :: 2 :: nil, nil, 0, 0, -1, nil, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		r <-= ("restrictns: " + err, nil, 0);
		return;
	}
	got := "";
	for(l := names("/dis"); l != nil; l = tl l) {
		n := hd l;
		low := "";
		for(i := 0; i < len n; i++) {
			c := n[i];
			if(c >= 'A' && c <= 'Z')
				c += 'a' - 'A';
			low[len low] = c;
		}
		if(low == "legacy")
			got += " " + n;
	}
	r <-= (nil, got, sys->stat("/dis/wm").t0 >= 0);
}

# A path grant of /dis/legacy gives nothing, however its name is
# cased: on a host that folds case /dis/Legacy is the same directory,
# and the grant was refused only as "legacy"
testPathGrantAnyCase(t: ref T)
{
	needconfined(t);
	r := chan of (string, string, int);
	for(l := "legacy" :: "Legacy" :: "LEGACY" :: "legacY" :: nil; l != nil; l = tl l) {
		spawn granted(hd l, r);
		(err, got, wm) := <-r;
		sys->remove(FOLD + hd l + "/" + hd l);
		sys->remove(FOLD + hd l);
		if(err != nil)
			t.fatal(hd l + ": " + err);
		t.assert(wm, "a path grant of /dis/wm, beside /dis/" + hd l + ", gives /dis/wm");
		t.assertnil(got, "a path grant of /dis/" + hd l + " puts no legacy tree in the agent's /dis");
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
	run("BoundOnce", testBoundOnce);
	run("ConfinedBeginsInCore", testConfinedBeginsInCore);
	run("ConfinedStaysInCore", testConfinedStaysInCore);
	run("NetToolGivenLegacy", testNetToolGivenLegacy);
	run("PathGrantAnyCase", testPathGrantAnyCase);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
