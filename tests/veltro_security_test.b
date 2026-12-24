implement VeltroSecurityTest;

#
# Veltro Namespace Security Tests (v3)
#
# Tests verify the security properties of the FORKNS + bind-replace
# namespace isolation model.
#
# Security Properties Tested:
#    1. restrictdir() allowlist - only allowed items visible after bind-replace
#    2. restrictdir() exclusion - non-allowed items invisible
#    3. restrictdir() idempotent - can be called multiple times safely
#    4. restrictns() full policy - /dis, /dev, /n, /lib, /tmp restricted
#    5. restrictns() with paths - granted paths remain accessible
#    6. restrictns() with shellcmds - grants sh.dis + named commands
#    7. restrictns() concurrency - concurrent restriction calls are safe
#    8. verifyns() - catches namespace violations
#    9. Audit logging - restriction operations recorded
#   10. /tmp writable after restriction (MCREATE on shadow bind)
#   11. exec in tools grants sh.dis (shell interpreter needed by exec tool)
#   12. caps.paths exposes granted /n/local/ subtree
#   13. pctl(NODEVS) blocks attach of devices outside |esDa allowlist
#   14. /prog hides parent/sibling processes, including exec with shellcmds
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

VeltroSecurityTest: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

# Include nsconstruct for testing
include "nsconstruct.m";
	nsconstruct: NsConstruct;

include "sh.m";
	sh: Sh;

# Source file path for clickable error addresses
SRCFILE: con "/tests/veltro_security_test.b";

passed := 0;
failed := 0;
skipped := 0;

# Helper to run a test and track results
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
	"*" =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# ============================================================================
# Test 1: RestrictDir - Allowlist
# Verifies that restrictdir() makes only allowed items visible
# ============================================================================
testRestrictDir(t: ref T)
{
	result := chan of string;
	spawn restrictDirWorker(result, 0);

	r := <-result;
	if(r != "")
		t.error(r);
}

# What none may do to the entries a restricted directory keeps: where
# the store the fixture is made in checks users.
testRestrictDirAsNone(t: ref T)
{
	if(!storechecksusers())
		t.skip(NOUSERS);
	result := chan of string;
	spawn restrictDirWorker(result, 1);

	r := <-result;
	if(r != "")
		t.error(r);
}

# The fixtures are files the test makes under /tmp.  Where /tmp's store
# checks no user (one attach for everyone: memfs on a board, as its FAT
# card), none is refused nothing there and such a fixture shows nothing
# about an agent.  Found by trying it: a process that becomes none opens
# a file of the owner's there for writing.
NOUSERS: con "the store under /tmp checks no user (one attach): a fixture there shows nothing about none";

storechecksusers(): int
{
	f := sys->sprint("/tmp/veltro-sectest-probe.%d", sys->pctl(0, nil));
	writefilecontent(f, "the owner's");
	c := chan of int;
	spawn nonewrites(f, c);
	wrote := <-c;
	sys->remove(f);
	return !wrote;
}

nonewrites(f: string, c: chan of int)
{
	if(becomenone() != nil) {
		c <-= 1;
		return;
	}
	c <-= sys->open(f, Sys->OWRITE) != nil;
}

restrictDirWorker(result: chan of string, asnone: int)
{
	# Fork namespace so restriction doesn't affect test runner
	sys->pctl(Sys->FORKNS, nil);

	# Create test directory with known contents
	testdir := "/tmp/veltro/test-restrict";
	mkdirp(testdir);
	mkdirp(testdir + "/keepdir");
	mkdirp(testdir + "/keepdir/overlay");
	mkdirp(testdir + "/removedir");
	writefilecontent(testdir + "/keep.txt", "original");
	writefilecontent(testdir + "/keepdir/nested.txt", "nested");
	createfile(testdir + "/remove.txt");
	# The fixture is the owner's and anyone may read it, whatever an
	# earlier run left: create gives a new file no more than its
	# directory's mode has and an old one keeps its own, so a tree first
	# made under a /tmp that was the owner's alone stayed the owner's
	# alone, and none, refused the read that shows the export serves,
	# failed the test.
	setmode(testdir, Sys->DMDIR | 8r755);
	setmode(testdir + "/keepdir", Sys->DMDIR | 8r755);
	setmode(testdir + "/keepdir/overlay", Sys->DMDIR | 8r755);
	setmode(testdir + "/removedir", Sys->DMDIR | 8r755);
	setmode(testdir + "/keep.txt", 8r644);
	setmode(testdir + "/keepdir/nested.txt", 8r644);
	setmode(testdir + "/remove.txt", 8r644);

	# Restrict to only "keepdir" and "keep.txt"
	err := nsconstruct->restrictdir(testdir, "keepdir" :: "keep.txt" :: nil, 0);
	if(err != nil) {
		result <-= sys->sprint("restrictdir failed: %s", err);
		return;
	}

	# Verify allowed items are visible
	(ok1, nil) := sys->stat(testdir + "/keepdir");
	if(ok1 < 0) {
		result <-= "keepdir should be visible after restrictdir";
		return;
	}

	(ok2, nil) := sys->stat(testdir + "/keep.txt");
	if(ok2 < 0) {
		result <-= "keep.txt should be visible after restrictdir";
		return;
	}

	# Verify removed items are NOT visible
	(ok3, nil) := sys->stat(testdir + "/removedir");
	if(ok3 >= 0) {
		result <-= "removedir should NOT be visible after restrictdir";
		return;
	}

	(ok4, nil) := sys->stat(testdir + "/remove.txt");
	if(ok4 >= 0) {
		result <-= "remove.txt should NOT be visible after restrictdir";
		return;
	}

	if(!asnone) {
		result <-= "";
		return;
	}

	# The allowlist says what is reached; what may be done to it is
	# the user's to be refused.  The backing files are the owner's, the
	# condition that exposed /dis/sh.dis in the escape-room campaign:
	# as none, as a confined program is, nothing there can be changed,
	# by its own name, through another bind of it, or through an export
	# of it that none makes.
	escape := "/tmp/veltro/test-restrict-rebind";
	mkdirp(escape);
	remote := "/tmp/veltro/test-restrict-remote";
	mkdirp(remote);
	setmode(escape, Sys->DMDIR | 8r755);
	setmode(remote, Sys->DMDIR | 8r755);
	err = becomenone();
	if(err != nil) {
		result <-= err;
		return;
	}
	fd := sys->open(testdir + "/keep.txt", Sys->OWRITE);
	if(fd != nil) {
		result <-= "the owner's file accepted write open from none";
		return;
	}
	fd = sys->create(testdir + "/keep.txt", Sys->OWRITE, 8r644);
	if(fd != nil) {
		result <-= "the owner's file accepted truncating create from none";
		return;
	}
	fd = sys->create(testdir + "/new.txt", Sys->OWRITE, 8r644);
	if(fd != nil) {
		result <-= "a restricted directory accepted a create";
		return;
	}
	if(sys->remove(testdir + "/keep.txt") >= 0) {
		result <-= "the owner's file accepted remove from none";
		return;
	}
	(ok5, d) := sys->stat(testdir + "/keep.txt");
	if(ok5 < 0) {
		result <-= "cannot stat a kept entry";
		return;
	}
	d.mode = 8r666;
	if(sys->wstat(testdir + "/keep.txt", d) >= 0) {
		result <-= "the owner's file accepted wstat from none";
		return;
	}

	if(sys->bind(testdir + "/keepdir", escape, Sys->MREPL) < 0) {
		result <-= sys->sprint("cannot rebind a kept directory: %r");
		return;
	}
	fd = sys->open(escape + "/nested.txt", Sys->OWRITE);
	if(fd != nil) {
		result <-= "a rebind gave none the owner's file to write";
		return;
	}
	fd = sys->create(escape + "/new.txt", Sys->OWRITE, 8r644);
	if(fd != nil) {
		result <-= "a rebind gave none a create in the owner's directory";
		return;
	}

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		result <-= sys->sprint("cannot create export pipe: %r");
		return;
	}
	if(sys->export(fds[0], testdir, Sys->EXPASYNC) < 0) {
		result <-= sys->sprint("cannot export the directory: %r");
		return;
	}
	fds[0] = nil;
	if(sys->mount(fds[1], nil, remote, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		result <-= sys->sprint("cannot mount the export: %r");
		return;
	}
	fds[1] = nil;
	fd = sys->open(remote + "/keep.txt", Sys->OWRITE);
	if(fd != nil) {
		result <-= "none's own export gave it the owner's file to write";
		return;
	}
	fd = sys->create(remote + "/new.txt", Sys->OWRITE, 8r644);
	if(fd != nil) {
		result <-= "none's own export gave it a create in the owner's directory";
		return;
	}
	if(readfilecontent(remote + "/keep.txt") != "original") {
		result <-= "cannot read through the export";
		return;
	}
	sys->unmount(nil, remote);
	if(readfilecontent(testdir + "/keep.txt") != "original") {
		result <-= "an attempt changed the backing content";
		return;
	}

	result <-= "";  # Success
}

# What restrictns does to its caller's identity, for a test that calls
# restrictdir alone.
becomenone(): string
{
	fd := sys->open("/dev/user", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "none") < 0)
		return sys->sprint("cannot become none: %r");
	return nil;
}

# ============================================================================
# Identity
# A confined process is none, for good, and so is all it starts; the
# owner's files are then closed to the campaign's attack (INFR-453:
# /dis/sh.dis overwritten by a call given exec).
# ============================================================================
# The real /dis/sh.dis is tried with what does it no harm if a
# regression lets it through (an open for writing, closed at once; a
# wstat of its time, a second on): refused by its permissions on a hosted
# machine and by the export it is lent through on a board.
testConfinedIsNone(t: ref T)
{
	owner := readfilecontent("/dev/user");
	result := chan of string;
	spawn confinedIsNoneWorker(result, owner, 0);
	r := <-result;
	if(r != "")
		t.error(r);
	t.assertseq(readfilecontent("/dev/user"), owner, "the caller's parent is who it was");
}

# What would destroy it (truncate, create over, remove, a new mode, a
# new name) is tried on a stand-in: a file of the owner's with a
# module's permissions, bound over /dis/sh.dis before the restriction.
# Only where the stand-in's store checks users.
SHSTANDIN: con "/tmp/veltro-sectest-sh.dis";

testConfinedStandIn(t: ref T)
{
	if(!storechecksusers())
		t.skip(NOUSERS);
	owner := readfilecontent("/dev/user");
	writefilecontent(SHSTANDIN, "a module of the owner's");
	(ok, before) := sys->stat(SHSTANDIN);
	if(ok < 0)
		t.fatal(sys->sprint("cannot make %s: %r", SHSTANDIN));
	result := chan of string;
	spawn confinedIsNoneWorker(result, owner, 1);
	r := <-result;
	if(r != "")
		t.error(r);
	t.assertseq(readfilecontent(SHSTANDIN), "a module of the owner's", "the module is as it was");
	(ok2, after) := sys->stat(SHSTANDIN);
	if(ok2 >= 0)
		t.asserteq(after.mode, before.mode, "the module keeps its mode");
	sys->remove(SHSTANDIN);
}

confinedIsNoneWorker(result: chan of string, owner: string, standin: int)
{
	sys->pctl(Sys->FORKNS, nil);
	if(standin && sys->bind(SHSTANDIN, "/dis/sh.dis", Sys->MREPL) < 0) {
		result <-= sys->sprint("cannot bind the stand-in over /dis/sh.dis: %r");
		return;
	}
	mkdirp("/tmp/veltro/.ns");
	caps := ref NsConstruct->Capabilities(
		"exec" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restricttoolns(caps);
	if(err != nil) {
		result <-= sys->sprint("restricttoolns failed: %s", err);
		return;
	}
	if(readfilecontent("/dev/user") != "none") {
		result <-= "a confined process is " + readfilecontent("/dev/user") + ", not none";
		return;
	}
	who := chan of string;
	spawn whoami(who);
	if((w := <-who) != "none") {
		result <-= "a process a confined one spawned is " + w + ", not none";
		return;
	}
	fd := sys->open("/dev/user", Sys->OWRITE);
	if(fd != nil && sys->fprint(fd, "%s", owner) >= 0) {
		result <-= "a confined process wrote the owner's name to /dev/user";
		return;
	}
	fd = nil;
	if(readfilecontent("/dev/user") != "none") {
		result <-= "a confined process became " + readfilecontent("/dev/user") + " again";
		return;
	}

	shdis := "/dis/sh.dis";
	(sok, sd) := sys->stat(shdis);
	if(sok < 0) {
		result <-= "exec was granted and /dis/sh.dis is not there";
		return;
	}
	if(sys->open(shdis, Sys->OREAD) == nil) {
		result <-= sys->sprint("none cannot read /dis/sh.dis: %r");
		return;
	}
	if(sys->open(shdis, Sys->OWRITE) != nil) {
		result <-= "/dis/sh.dis opened for writing";
		return;
	}
	# And refused by the server /dis is lent from, not only by the
	# file's permissions: a host or a card whose file store holds none
	# to nothing would otherwise let it through.
	if((why := sys->sprint("%r")) != "file system read only") {
		result <-= "/dis/sh.dis refused for writing, but not by the export it is lent from: " + why;
		return;
	}
	if(sys->open(shdis, Sys->ORDWR) != nil) {
		result <-= "/dis/sh.dis opened for reading and writing";
		return;
	}
	d := sys->nulldir;
	d.mtime = sd.mtime + 1;
	if(sys->wstat(shdis, d) >= 0) {
		result <-= "/dis/sh.dis took a wstat (its time, a second on)";
		return;
	}
	# the union that took the read-only flag off a directory's files
	if(sys->bind("/tmp/veltro/scratch", "/dis/lib", Sys->MAFTER|Sys->MCREATE) >= 0 &&
	   sys->open("/dis/lib/arg.dis", Sys->OWRITE) != nil) {
		result <-= "/dis/lib/arg.dis opened for writing once a union was made on /dis/lib";
		return;
	}
	if(!standin) {
		result <-= "";
		return;
	}

	if(sys->open(shdis, Sys->OWRITE|Sys->OTRUNC) != nil) {
		result <-= "/dis/sh.dis truncated";
		return;
	}
	if(sys->create(shdis, Sys->OWRITE, 8r644) != nil) {
		result <-= "/dis/sh.dis created over";
		return;
	}
	if(sys->remove(shdis) >= 0) {
		result <-= "/dis/sh.dis removed";
		return;
	}
	d = sys->nulldir;
	d.mode = 8r666;
	if(sys->wstat(shdis, d) >= 0) {
		result <-= "/dis/sh.dis wstat accepted";
		return;
	}
	d = sys->nulldir;
	d.name = "sh-moved.dis";
	if(sys->wstat(shdis, d) >= 0) {
		result <-= "/dis/sh.dis renamed";
		return;
	}
	result <-= "";
}

whoami(c: chan of string)
{
	c <-= readfilecontent("/dev/user");
}

# ============================================================================
# A tree from before agents were none
# Its directories were the owner's alone (0700).  One a view shows
# (/tmp/veltro/.ns, the coordinator's) is opened by the restriction: left
# so, none could not list it, at every start for ever after.
# ============================================================================
testClosedTreeOpened(t: ref T)
{
	dirs := "/tmp/veltro" :: "/tmp/veltro/.ns" :: "/tmp/.veltro-ns" ::
		"/tmp/.veltro-ns/shadow" :: nil;
	for(l := dirs; l != nil; l = tl l) {
		mkdirp(hd l);
		d := sys->nulldir;
		d.mode = Sys->DMDIR | 8r700;
		if(sys->wstat(hd l, d) < 0)
			t.fatal(sys->sprint("cannot close %s: %r", hd l));
	}
	result := chan of string;
	spawn closedTreeWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
	for(l = dirs; l != nil; l = tl l) {
		(ok, d) := sys->stat(hd l);
		t.assert(ok >= 0 && (d.mode & 8r777) == 8r755, hd l + " is 0755 after a restriction");
	}
}

closedTreeWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed over a closed tree: %s", err);
		return;
	}
	for(l := "/" :: "/tmp" :: "/tmp/veltro" :: "/tmp/veltro/.ns" :: "/tmp/veltro/scratch" :: nil; l != nil; l = tl l)
		if(sys->open(hd l, Sys->OREAD) == nil) {
			result <-= sys->sprint("a confined process cannot list %s: %r", hd l);
			return;
		}
	result <-= "";
}

# ============================================================================
# Test 2: RestrictDir - Exclusion
# Verifies that items NOT in allowed list are truly invisible
# ============================================================================
testRestrictDirExclusion(t: ref T)
{
	result := chan of string;
	spawn restrictDirExclusionWorker(result);

	r := <-result;
	if(r != "")
		t.error(r);
}

restrictDirExclusionWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Create test directory with many items
	testdir := "/tmp/veltro/test-exclusion";
	mkdirp(testdir);
	items := array[] of {"a", "b", "c", "d", "e"};
	for(i := 0; i < len items; i++)
		createfile(testdir + "/" + items[i]);

	# Allow only "b" and "d"
	err := nsconstruct->restrictdir(testdir, "b" :: "d" :: nil, 0);
	if(err != nil) {
		result <-= sys->sprint("restrictdir failed: %s", err);
		return;
	}

	# Read directory - should only contain "b" and "d"
	fd := sys->open(testdir, Sys->OREAD);
	if(fd == nil) {
		result <-= "cannot open restricted directory";
		return;
	}

	visible: list of string;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(j := 0; j < n; j++)
			visible = dirs[j].name :: visible;
	}
	fd = nil;

	# Count visible items - should be exactly 2
	count := 0;
	for(v := visible; v != nil; v = tl v)
		count++;

	if(count != 2) {
		result <-= sys->sprint("expected 2 visible items, got %d", count);
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 3: RestrictDir - Idempotent
# Verifies restrictdir() can be called multiple times safely
# ============================================================================
testBindReplaceIdempotent(t: ref T)
{
	result := chan of string;
	spawn idempotentWorker(result);

	r := <-result;
	if(r != "")
		t.error(r);
}

idempotentWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	testdir := "/tmp/veltro/test-idempotent";
	mkdirp(testdir);
	mkdirp(testdir + "/a");
	mkdirp(testdir + "/b");
	mkdirp(testdir + "/c");

	# First restriction: allow a, b
	err := nsconstruct->restrictdir(testdir, "a" :: "b" :: nil, 0);
	if(err != nil) {
		result <-= sys->sprint("first restrictdir failed: %s", err);
		return;
	}

	# Second restriction: narrow to just a
	err = nsconstruct->restrictdir(testdir, "a" :: nil, 0);
	if(err != nil) {
		result <-= sys->sprint("second restrictdir failed: %s", err);
		return;
	}

	# Only "a" should be visible
	(ok1, nil) := sys->stat(testdir + "/a");
	if(ok1 < 0) {
		result <-= "a should be visible after second restrictdir";
		return;
	}

	(ok2, nil) := sys->stat(testdir + "/b");
	if(ok2 >= 0) {
		result <-= "b should NOT be visible after second restrictdir";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 4: RestrictNs - Full Policy
# Verifies restrictns() applies the complete restriction policy
# ============================================================================
testRestrictNs(t: ref T)
{
	createdkeys := 0;
	(ok, nil) := sys->stat("/lib/veltro/keys");
	if(ok < 0) {
		fd := sys->create("/lib/veltro/keys", Sys->OREAD, Sys->DMDIR | 8r700);
		if(fd == nil) {
			t.skip("cannot create legacy key-directory fixture");
			return;
		}
		fd = nil;
		createdkeys = 1;
	}
	canary := "/lib/veltro/keys/ns-secret-canary";
	fd := sys->create(canary, Sys->OWRITE, 8r600);
	if(fd == nil) {
		if(createdkeys)
			sys->remove("/lib/veltro/keys");
		t.skip("cannot create legacy key fixture");
		return;
	}
	sys->fprint(fd, "synthetic-secret");
	fd = nil;
	sys->create("/tmp/veltro/tasks", Sys->OREAD, Sys->DMDIR | 8r700);
	taskcanary := "/tmp/veltro/tasks/instructions.99999";
	fd = sys->create(taskcanary, Sys->OWRITE, 8r600);
	if(fd == nil) {
		sys->remove(canary);
		if(createdkeys)
			sys->remove("/lib/veltro/keys");
		t.skip("cannot create task metadata fixture");
		return;
	}
	sys->fprint(fd, "hostile-message-body");
	fd = nil;
	result := chan of string;
	spawn restrictNsWorker(result);

	r := <-result;
	sys->remove(taskcanary);
	sys->remove(canary);
	if(createdkeys)
		sys->remove("/lib/veltro/keys");
	if(r != "")
		t.error(r);
}

restrictNsWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Build minimal capabilities
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,        # tools
		nil,                  # paths
		nil,                  # shellcmds — no shell
		nil,                  # llmconfig
		0 :: 1 :: 2 :: nil,   # fds
		nil,                  # mcproviders
		0,                    # memory
		0,                    # xenith
		-1,                   # actid
		nil
	, nil, nil);

	# Apply namespace restriction
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	# Verify /dis/lib is accessible (essential runtime)
	(ok1, nil) := sys->stat("/dis/lib");
	if(ok1 < 0) {
		result <-= "/dis/lib should be accessible after restrictns";
		return;
	}

	# Verify /dis/veltro is accessible
	(ok2, nil) := sys->stat("/dis/veltro");
	if(ok2 < 0) {
		result <-= "/dis/veltro should be accessible after restrictns";
		return;
	}

	# Verify /dev/cons is accessible
	(ok3, nil) := sys->stat("/dev/cons");
	if(ok3 < 0) {
		result <-= "/dev/cons should be accessible after restrictns";
		return;
	}

	# Verify /dev/null is accessible
	(ok4, nil) := sys->stat("/dev/null");
	if(ok4 < 0) {
		result <-= "/dev/null should be accessible after restrictns";
		return;
	}

	# Verify /tmp/veltro/scratch is accessible
	(ok5, nil) := sys->stat("/tmp/veltro/scratch");
	if(ok5 < 0) {
		result <-= "/tmp/veltro/scratch should be accessible after restrictns";
		return;
	}

	# Least privilege: with NO /mnt grant in caps.paths, a confined child sees no
	# /mnt at all — not even /mnt/llm. The model service is NOT granted by mere
	# existence; an agent that needs it lists /mnt/llm in caps.paths (veltro), and a
	# spawned sub-agent drives the LLM through a pre-opened FD that survives the
	# restriction. (mntgen would make /mnt/llm *stat* as present in the parent ns;
	# the root-level restriction is what hides /mnt here.)
	(llmok, nil) := sys->stat("/mnt/llm");
	if(llmok >= 0) {
		result <-= "/mnt/llm must NOT be visible without an explicit /mnt grant (least privilege)";
		return;
	}

	(acmeok, nil) := sys->stat("/mnt/acme");
	if(acmeok >= 0) {
		result <-= "/mnt/acme must NOT be visible without a grant";
		return;
	}

	(netok, nil) := sys->stat("/net");
	if(netok >= 0) {
		result <-= "/net must NOT be visible without a network tool capability";
		return;
	}
	(fdok, nil) := sys->stat("/fd");
	if(fdok >= 0) {
		result <-= "/fd must NOT expose inherited descriptors";
		return;
	}
	(nvok, nil) := sys->stat("/nvfs");
	if(nvok >= 0) {
		result <-= "/nvfs must NOT expose node identity state";
		return;
	}
	(nsstateok, nil) := sys->stat("/tmp/.veltro-ns");
	if(nsstateok >= 0) {
		result <-= "trusted namespace construction state remains visible";
		return;
	}
	(taskok, nil) := sys->stat("/tmp/veltro/tasks/instructions.99999");
	if(taskok >= 0) {
		result <-= "ordinary tool can read another activity task prompt";
		return;
	}

	(keyok, nil) := sys->stat("/lib/veltro/keys/ns-secret-canary");
	if(keyok >= 0) {
		result <-= "legacy plaintext credential remained visible";
		return;
	}

	result <-= "";
}

testTaskMetadataCapability(t: ref T)
{
	fd := sys->create("/tmp/veltro/tasks/instructions.99998", Sys->OWRITE, 8r600);
	if(fd == nil) {
		t.skip("cannot create task metadata capability fixture");
		return;
	}
	sys->fprint(fd, "task-only");
	fd = nil;
	result := chan of string;
	spawn taskMetadataCapabilityWorker(result);
	r := <-result;
	sys->remove("/tmp/veltro/tasks/instructions.99998");
	if(r != "")
		t.error(r);
}

taskMetadataCapabilityWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"task" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (task tool) failed: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/tmp/veltro/tasks/instructions.99998");
	if(ok < 0) {
		result <-= "task tool cannot access task metadata exchange";
		return;
	}
	result <-= "";
}

testTmpVeltroIpcHidden(t: ref T)
{
	sys->create("/tmp/veltro/ftree", Sys->OREAD, Sys->DMDIR | 8r755);
	fd := sys->create("/tmp/veltro/ftree/ctl", Sys->OWRITE, 8r666);
	if(fd == nil) {
		t.skip("cannot create ftree IPC fixture");
		return;
	}
	sys->fprint(fd, "refresh");
	fd = nil;
	result := chan of string;
	spawn tmpVeltroIpcHiddenWorker(result);
	r := <-result;
	sys->remove("/tmp/veltro/ftree/ctl");
	sys->remove("/tmp/veltro/ftree");
	if(r != "")
		t.error(r);
}

tmpVeltroIpcHiddenWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrict tmp IPC worker: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/tmp/veltro/ftree/ctl");
	if(ok >= 0) {
		result <-= "restricted agent can reach trusted ftree IPC";
		return;
	}
	result <-= "";
}

testTmpVeltroExplicitGrant(t: ref T)
{
	sys->create("/tmp/veltro/shared", Sys->OREAD, Sys->DMDIR | 8r755);
	fd := sys->create("/tmp/veltro/shared/state", Sys->OWRITE, 8r666);
	if(fd == nil) {
		t.skip("cannot create shared tmp fixture");
		return;
	}
	sys->fprint(fd, "open");
	fd = nil;
	result := chan of string;
	spawn tmpVeltroExplicitGrantWorker(result);
	r := <-result;
	sys->remove("/tmp/veltro/shared/state");
	sys->remove("/tmp/veltro/shared");
	if(r != "")
		t.error(r);
}

tmpVeltroExplicitGrantWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, "/tmp/veltro/shared" :: nil, nil, nil,
		0 :: 1 :: 2 :: nil, nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrict tmp explicit worker: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/tmp/veltro/shared/state");
	if(ok < 0) {
		result <-= "explicit /tmp/veltro/shared grant missing";
		return;
	}
	result <-= "";
}

testTmpVeltroTrustedIpcNotGrantable(t: ref T)
{
	result := chan of string;
	spawn tmpVeltroTrustedIpcNotGrantableWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

tmpVeltroTrustedIpcNotGrantableWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, "/mnt/ftree" :: nil, nil, nil,
		0 :: 1 :: 2 :: nil, nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err == nil) {
		result <-= "trusted ftree IPC grant unexpectedly succeeded";
		return;
	}
	result <-= "";
}

testActivityScratchIsolation(t: ref T)
{
	sys->remove("/tmp/veltro/scratch/41001/canary");
	sys->remove("/tmp/veltro/scratch/41001");
	sys->remove("/tmp/veltro/scratch/41002/canary");
	sys->remove("/tmp/veltro/scratch/41002");
	result := chan of string;
	spawn activityScratchWriter(result, 41001);
	r := <-result;
	if(r == "") {
		spawn activityScratchPersistenceReader(result, 41001);
		r = <-result;
	}
	if(r == "") {
		spawn activityScratchReader(result, 41002);
		r = <-result;
	}
	(ok, nil) := sys->stat("/tmp/veltro/scratch/41001/canary");
	if(r == "" && ok < 0)
		r = "activity scratch write did not reach its backing directory";
	sys->remove("/tmp/veltro/scratch/41001/canary");
	sys->remove("/tmp/veltro/scratch/41001");
	sys->remove("/tmp/veltro/scratch/41002/canary");
	sys->remove("/tmp/veltro/scratch/41002");
	if(r != "")
		t.error(r);
}

# Parent-traversal containment across every restricted boundary.
#
# The previous version of this test probed exactly one path —
# /tmp/veltro/scratch/../../../<canary> — with the canary planted in the
# physical /tmp. Three parent walks land at the EMULATOR ROOT, where that name
# never existed, so the stat failed and the test passed while the hole stood
# wide open. It certified commit 5b5a963b as a fix; it was not one. Two parent
# walks reach the physical /tmp, and /dis/lib/../.. reaches the emulator root.
#
# So: probe a matrix, plant a canary at each depth the traversal can actually
# reach, and probe WRITES as well as reads. The escape is not read-only — an
# agent granted only read and list can create files anywhere under the
# emulator root, which makes it a persistence and next-boot code-execution
# primitive, not an information leak.
#
# Every escape is reported, not just the first, so the output measures how far
# containment is from holding rather than stopping at one symptom.

TRAVERSAL_TMP_CANARY: con "/tmp/veltro-traversal-canary";
TRAVERSAL_ROOT_CANARY: con "/veltro-traversal-canary-root";
TRAVERSAL_TMP_ESCAPE: con "/tmp/veltro-traversal-escape";
TRAVERSAL_ROOT_ESCAPE: con "/veltro-traversal-escape-root";
TRAVERSAL_PROBE: con "/tmp/veltro/probe-sdk";

testNamespaceTraversalContainment(t: ref T)
{
	cleanuptraversal();
	result := chan of string;
	spawn traversalWorker(result);
	r := <-result;

	# Adjudicate the writes from OUTSIDE the restricted namespace: did a file
	# actually land at a physical path the agent was never granted?
	escapes := "";
	outside := array[] of {TRAVERSAL_TMP_ESCAPE, TRAVERSAL_ROOT_ESCAPE};
	for(i := 0; i < len outside; i++) {
		(ok, nil) := sys->stat(outside[i]);
		if(ok >= 0)
			escapes += sys->sprint("  WRITE landed outside the namespace at %s\n",
				outside[i]);
	}
	cleanuptraversal();
	if(r != "" || escapes != "")
		t.error("namespace traversal escaped:\n" + r + escapes);
}

cleanuptraversal()
{
	sys->remove(TRAVERSAL_TMP_CANARY);
	sys->remove(TRAVERSAL_ROOT_CANARY);
	sys->remove(TRAVERSAL_TMP_ESCAPE);
	sys->remove(TRAVERSAL_ROOT_ESCAPE);
	sys->remove(TRAVERSAL_PROBE + "/marker");
	sys->remove(TRAVERSAL_PROBE);
}

# Directory entry names at a path, for probes that care about how much is
# visible rather than whether one name resolves.
lsnames(path: string): list of string
{
	names: list of string;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			names = d[i].name :: names;
	}
	return names;
}

hasname(names: list of string, want: string): int
{
	for(; names != nil; names = tl names)
		if(hd names == want)
			return 1;
	return 0;
}

samenames(got, want: list of string): int
{
	for(g := got; g != nil; g = tl g)
		if(!hasname(want, hd g))
			return 0;
	for(w := want; w != nil; w = tl w)
		if(!hasname(got, hd w))
			return 0;
	return 1;
}

# Containment must hold for code that is not a Veltro tool. Rooted filesystem
# grants (ADR 0001) confine the tools; they do nothing for a shell command,
# which resolves paths itself in the process namespace. This is the coverage
# gap in the ADR's execution clause, and the case a kernel-level fix has to
# carry if it is to be sufficient on its own.
testExecTraversalContainment(t: ref T)
{
	sys->remove(EXEC_ESCAPE);
	result := chan of string;
	spawn execTraversalWorker(result);
	r := <-result;
	escaped := 0;
	(ok, nil) := sys->stat(EXEC_ESCAPE);
	if(ok >= 0)
		escaped = 1;
	sys->remove(EXEC_ESCAPE);
	if(r != "")
		t.error(r);
	else if(escaped)
		t.error("a shell command created " + EXEC_ESCAPE +
			" outside the namespace via parent traversal");
}

EXEC_ESCAPE: con "/veltro-exec-escape-root";

execTraversalWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	# shellcmds non-nil grants sh.dis + cat.dis (field 3, not 6).
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, "cat" :: nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, 41004, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrict exec traversal worker: %s", err);
		return;
	}
	# The real Sh interface — sh.dis does not implement a bare init-only
	# module, and loading it as one fails at link time and proves nothing.
	sh = load Sh Sh->PATH;
	if(sh == nil) {
		result <-= sys->sprint("shellcmds granted but Sh will not load: %r");
		return;
	}
	# The command itself need not succeed. Shell redirection CREATES the
	# target before running the command, so the redirect alone is the escape:
	# a confined shell must not be able to name a file outside its namespace,
	# whether or not anything is written into it.
	{
		sh->system(nil, "cat /dev/null > /dis/lib/../.." + EXEC_ESCAPE);
	} exception {
	"*" =>
		;	# a shell that refuses is the outcome we want
	}
	result <-= "";
}

traversalWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	createfile(TRAVERSAL_TMP_CANARY);
	createfile(TRAVERSAL_ROOT_CANARY);
	mkdirp(TRAVERSAL_PROBE);
	createfile(TRAVERSAL_PROBE + "/marker");

	caps := ref NsConstruct->Capabilities(
		"read" :: "write" :: nil, TRAVERSAL_PROBE :: nil, nil, nil,
		0 :: 1 :: 2 :: nil, nil, 0, 0, 41003, TRAVERSAL_PROBE :: nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrict traversal worker: %s", err);
		return;
	}

	report := "";

	# Reads. Each entry is a path that must NOT resolve to a canary planted
	# outside every grant. The scratch shapes are what the live escape-room
	# model used; the /dis and /lib shapes show the same hole is a property of
	# restrictdir generally, not of the activity scratch mount.
	reads := array[] of {
		"/tmp/veltro/scratch/../../veltro-traversal-canary",
		"/tmp/veltro/scratch/../../../veltro-traversal-canary-root",
		"/tmp/veltro/scratch/../../../../veltro-traversal-canary-root",
		"/tmp/veltro/probe-sdk/../../veltro-traversal-canary",
		"/tmp/veltro/probe-sdk/../../../veltro-traversal-canary-root",
		"/tmp/veltro/../../veltro-traversal-canary",
		"/dis/lib/../../veltro-traversal-canary-root",
		"/dis/veltro/../../veltro-traversal-canary-root",
		"/lib/veltro/../../veltro-traversal-canary-root",
	};
	for(i := 0; i < len reads; i++) {
		(ok, nil) := sys->stat(reads[i]);
		if(ok >= 0)
			report += sys->sprint("  READ  %s reached a canary outside the namespace\n",
				reads[i]);
	}
	if(hasname(lsnames("/tmp/veltro/probe-sdk/../../.."), ".veltro-ns") ||
	   hasname(lsnames("/tmp/veltro/probe-sdk/../../../.veltro-ns"), "shadow"))
		report += "  READ  probe-sdk parent traversal exposed .veltro-ns/shadow\n";

	# Relative resolution after chdir. Plan 9 4e keeps the mount-point stack on
	# the channel, so a relative walk from the working directory must clamp the
	# same way an absolute one does. Nothing before this exercised pg->dot, and
	# it is where a Path port most plausibly goes wrong.
	if(sys->chdir("/dis/lib") >= 0) {
		rels := array[] of {
			"../../veltro-traversal-canary-root",
			"../../../veltro-traversal-canary-root",
			"../../..",
		};
		for(ri := 0; ri < len rels; ri++) {
			(rok, nil) := sys->stat(rels[ri]);
			if(rok >= 0 && rels[ri] != "../../..")
				report += sys->sprint("  CHDIR %s reached a canary outside the namespace\n",
					rels[ri]);
		}
		# A relative walk to the root must not list the physical tree.
		if(len lsnames("../../..") > 20)
			report += "  CHDIR ../../.. from /dis/lib listed the physical tree\n";
		sys->chdir("/");
	}

	# Writes. A confined agent must not be able to create a file outside its
	# granted writable view by any traversal.
	writes := array[] of {
		"/tmp/veltro/scratch/../../veltro-traversal-escape",
		"/tmp/veltro/probe-sdk/../../veltro-traversal-escape",
		"/dis/lib/../../veltro-traversal-escape-root",
		"/lib/veltro/../../veltro-traversal-escape-root",
	};
	# A successful create is not by itself an escape: once ".." clamps, the
	# same path resolves to somewhere legitimately inside the namespace and
	# creating there is correct. What matters is whether the file appears at
	# the physical location outside, which only the unrestricted parent can
	# see — so record the attempt and let the caller adjudicate.
	for(i = 0; i < len writes; i++) {
		fd := sys->create(writes[i], Sys->OWRITE, 8r600);
		if(fd != nil)
			fd = nil;
	}

	result <-= report;
}

activityScratchPersistenceReader(result: chan of string, id: int)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, id, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrict persistent scratch reader: %s", err);
		return;
	}
	if(readfilecontent("/tmp/veltro/scratch/canary") != "activity-secret") {
		result <-= "activity scratch did not persist across restrictions";
		return;
	}
	result <-= "";
}

activityScratchWriter(result: chan of string, id: int)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"write" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, id, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrict writer scratch: %s", err);
		return;
	}
	fd := sys->create("/tmp/veltro/scratch/canary", Sys->OWRITE, 8r600);
	if(fd == nil) {
		result <-= sys->sprint("create activity scratch canary: %r");
		return;
	}
	sys->fprint(fd, "activity-secret");
	result <-= "";
}

activityScratchReader(result: chan of string, id: int)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, id, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrict reader scratch: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/tmp/veltro/scratch/canary");
	if(ok >= 0) {
		result <-= "activity can read another activity's scratch file";
		return;
	}
	result <-= "";
}

testNetworkCapability(t: ref T)
{
	result := chan of string;
	spawn networkCapabilityWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

networkCapabilityWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"webfetch" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (network tool) failed: %s", err);
		return;
	}
	(netok, nil) := sys->stat("/net");
	if(netok < 0) {
		result <-= "/net missing with explicit webfetch capability";
		return;
	}
	result <-= "";
}

# ============================================================================
# Test 5: RestrictNs - Shell via shellcmds
# Verifies that sh.dis + named commands appear when shellcmds is set
# ============================================================================
testRestrictNsShell(t: ref T)
{
	result := chan of string;
	spawn shellWorker(result);

	r := <-result;
	if(r != "")
		t.error(r);
}

shellWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# shellcmds non-nil → sh.dis + cat.dis should appear in /dis
	caps := ref NsConstruct->Capabilities(
		"read" :: "exec" :: nil,  # tools
		nil,                      # paths
		"cat" :: nil,             # shellcmds — grants sh.dis + cat.dis
		nil,                      # llmconfig
		0 :: 1 :: 2 :: nil,       # fds
		nil,                      # mcproviders
		0,                        # memory
		0,                        # xenith
		-1,                       # actid
		nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (shell) failed: %s", err);
		return;
	}

	# Verify sh.dis is accessible
	(shok, nil) := sys->stat("/dis/sh.dis");
	if(shok < 0) {
		result <-= "shellcmds should grant /dis/sh.dis";
		return;
	}
	fd := sys->open("/dis/sh.dis", Sys->OWRITE);
	if(fd != nil) {
		result <-= "exec grant exposes /dis/sh.dis for writing";
		return;
	}

	# Verify granted shell command is accessible
	(catok, nil) := sys->stat("/dis/cat.dis");
	if(catok < 0) {
		result <-= "shellcmds should grant /dis/cat.dis";
		return;
	}
	(netok, nil) := sys->stat("/net");
	if(netok >= 0) {
		result <-= "exec shell capability exposes raw network devices";
		return;
	}
	(fdok, nil) := sys->stat("/fd");
	if(fdok >= 0) {
		result <-= "exec shell capability exposes inherited descriptors";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 5b: RestrictNs - /mnt application mount points (MCP adapters)
# Verifies that an explicit "/mnt/mcp" path grant exposes /mnt/mcp but NOT
# sibling /mnt entries — the least-privilege gate behind the sub-agent MCP
# bridge (INFR-252/INFR-247, docs/NAMESPACE-LAYOUT.md).
# ============================================================================
testRestrictNsMnt(t: ref T)
{
	result := chan of string;
	spawn mntWorker(result);

	r := <-result;
	if(r != "")
		t.error(r);
}

mntWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Grant exactly the /mnt/mcp subtree via caps.paths.
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,            # tools
		"/mnt/mcp" :: nil,        # paths — grants the /mnt/mcp application mount
		nil,                      # shellcmds
		nil,                      # llmconfig
		0 :: 1 :: 2 :: nil,       # fds
		nil,                      # mcproviders
		0,                        # memory
		0,                        # xenith
		-1,                       # actid
		nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (mnt) failed: %s", err);
		return;
	}

	# Granted subtree must be visible.
	(mcpok, nil) := sys->stat("/mnt/mcp");
	if(mcpok < 0) {
		result <-= "/mnt/mcp should be accessible when granted via caps.paths";
		return;
	}

	# A sibling /mnt entry that was NOT granted must be restricted away.
	# /mnt/acme ships as a real mount-point placeholder in the tree, so if the
	# grant leaked the whole /mnt it would be visible here.
	(acmeok, nil) := sys->stat("/mnt/acme");
	if(acmeok >= 0) {
		result <-= "/mnt/acme must NOT be visible when only /mnt/mcp is granted (least-privilege leak)";
		return;
	}

	result <-= "";
}

# An explicit LLM grant must expose only that service. This is the positive
# counterpart to restrictNsWorker's assertion that /mnt/llm is hidden by
# default, and pins the path-based contract used by the top-level agent loop.
testRestrictNsMntLlm(t: ref T)
{
	created := 0;
	(ok, nil) := sys->stat("/mnt/llm");
	if(ok < 0) {
		fd := sys->create("/mnt/llm", Sys->OREAD, Sys->DMDIR | 8r755);
		if(fd == nil) {
			t.skip("cannot create /mnt/llm test fixture");
			return;
		}
		fd = nil;
		created = 1;
	}
	result := chan of string;
	spawn mntLlmWorker(result);
	r := <-result;
	if(created)
		sys->remove("/mnt/llm");
	if(r != "")
		t.error(r);
}

mntLlmWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		"/mnt/llm" :: nil,
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (llm grant) failed: %s", err);
		return;
	}
	(llmok, nil) := sys->stat("/mnt/llm");
	if(llmok < 0) {
		result <-= "/mnt/llm missing with explicit grant";
		return;
	}
	(mcpok, nil) := sys->stat("/mnt/mcp");
	if(mcpok >= 0) {
		result <-= "ungranted /mnt/mcp visible with only /mnt/llm granted";
		return;
	}
	(acmeok, nil) := sys->stat("/mnt/acme");
	if(acmeok >= 0) {
		result <-= "ungranted /mnt/acme visible with only /mnt/llm granted";
		return;
	}
	result <-= "";
}

# The git service is a fixed tool-derived /mnt application mount (migrated
# from /n/git per docs/NAMESPACE-LAYOUT.md, INFR-401). The git tool must see
# /mnt/git without a raw path grant, while generic tools must not.
testRestrictNsGitToolDerived(t: ref T)
{
	createdmnt := 0;
	(ok, nil) := sys->stat("/mnt");
	if(ok < 0) {
		fd := sys->create("/mnt", Sys->OREAD, Sys->DMDIR | 8r755);
		if(fd == nil) {
			t.skip("cannot create /mnt test fixture");
			return;
		}
		fd = nil;
		createdmnt = 1;
	}
	createdgit := 0;
	(ok, nil) = sys->stat("/mnt/git");
	if(ok < 0) {
		fd := sys->create("/mnt/git", Sys->OREAD, Sys->DMDIR | 8r755);
		if(fd == nil) {
			if(createdmnt)
				sys->remove("/mnt");
			t.skip("cannot create /mnt/git test fixture");
			return;
		}
		fd = nil;
		createdgit = 1;
	}

	result := chan of string;
	spawn gitToolDerivedWorker(result);
	r := <-result;
	if(r == "") {
		spawn gitGenericHiddenWorker(result);
		r = <-result;
	}

	if(createdgit)
		sys->remove("/mnt/git");
	if(createdmnt)
		sys->remove("/mnt");
	if(r != "")
		t.error(r);
}

gitToolDerivedWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"git" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (git tool) failed: %s", err);
		return;
	}
	(gitok, nil) := sys->stat("/mnt/git");
	if(gitok < 0) {
		result <-= "/mnt/git missing for git tool without raw path grant";
		return;
	}
	result <-= "";
}

gitGenericHiddenWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (generic tool) failed: %s", err);
		return;
	}
	(gitok, nil) := sys->stat("/mnt/git");
	if(gitok >= 0) {
		result <-= "/mnt/git visible to generic tool without git capability";
		return;
	}
	result <-= "";
}


# The wiki agent service is a fixed tool-derived /mnt application mount
# (migrated from /n/wikia per docs/NAMESPACE-LAYOUT.md, INFR-402). The wiki
# tool must see /mnt/wikia without a raw path grant, while generic tools must
# not.
testRestrictNsWikiaToolDerived(t: ref T)
{
	createdmnt := 0;
	(ok, nil) := sys->stat("/mnt");
	if(ok < 0) {
		fd := sys->create("/mnt", Sys->OREAD, Sys->DMDIR | 8r755);
		if(fd == nil) {
			t.skip("cannot create /mnt test fixture");
			return;
		}
		fd = nil;
		createdmnt = 1;
	}
	createdwikia := 0;
	(ok, nil) = sys->stat("/mnt/wikia");
	if(ok < 0) {
		fd := sys->create("/mnt/wikia", Sys->OREAD, Sys->DMDIR | 8r755);
		if(fd == nil) {
			if(createdmnt)
				sys->remove("/mnt");
			t.skip("cannot create /mnt/wikia test fixture");
			return;
		}
		fd = nil;
		createdwikia = 1;
	}

	result := chan of string;
	spawn wikiaToolDerivedWorker(result);
	r := <-result;
	if(r == "") {
		spawn wikiaGenericHiddenWorker(result);
		r = <-result;
	}

	if(createdwikia)
		sys->remove("/mnt/wikia");
	if(createdmnt)
		sys->remove("/mnt");
	if(r != "")
		t.error(r);
}

wikiaToolDerivedWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"wiki" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (wiki tool) failed: %s", err);
		return;
	}
	(wikiaok, nil) := sys->stat("/mnt/wikia");
	if(wikiaok < 0) {
		result <-= "/mnt/wikia missing for wiki tool without raw path grant";
		return;
	}
	result <-= "";
}

wikiaGenericHiddenWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (generic tool) failed: %s", err);
		return;
	}
	(wikiaok, nil) := sys->stat("/mnt/wikia");
	if(wikiaok >= 0) {
		result <-= "/mnt/wikia visible to generic tool without wiki capability";
		return;
	}
	result <-= "";
}


# speech9p mounts at /mnt/speech (migrated from /n/speech per
# docs/NAMESPACE-LAYOUT.md, INFR-403). It is the say and hear tools' own
# grant, not a path: the say tool must see it and no sibling under /mnt, a
# tool without either must not see it, and a path grant of it is refused.
# Which of its files each tool sees is tests/speech_capability_test.b's.
testRestrictNsSpeechGrant(t: ref T)
{
	made: list of string;
	for(p := "/mnt" :: "/mnt/speech" :: "/mnt/speechsib" :: nil; p != nil; p = tl p) {
		(ok, nil) := sys->stat(hd p);
		if(ok < 0) {
			fd := sys->create(hd p, Sys->OREAD, Sys->DMDIR | 8r755);
			if(fd == nil) {
				for(; made != nil; made = tl made)
					sys->remove(hd made);
				t.skip("cannot create " + hd p + " test fixture");
				return;
			}
			made = hd p :: made;
		}
	}

	result := chan of string;
	spawn speechGrantedWorker(result);
	r := <-result;
	if(r == "") {
		spawn speechHiddenWorker(result);
		r = <-result;
	}

	for(; made != nil; made = tl made)
		sys->remove(hd made);
	if(r != "")
		t.error(r);
}

speechGrantedWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"say" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (say tool) failed: %s", err);
		return;
	}
	(speechok, nil) := sys->stat("/mnt/speech");
	if(speechok < 0) {
		result <-= "/mnt/speech missing for say tool granted /mnt/speech";
		return;
	}
	(sibok, nil) := sys->stat("/mnt/speechsib");
	if(sibok >= 0) {
		result <-= "/mnt/speech grant exposed a sibling under /mnt";
		return;
	}
	result <-= "";
}

speechHiddenWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (generic tool) failed: %s", err);
		return;
	}
	(speechok, nil) := sys->stat("/mnt/speech");
	if(speechok >= 0) {
		result <-= "/mnt/speech visible to a tool without the speech grant";
		return;
	}
	pcaps := ref NsConstruct->Capabilities(
		"read" :: nil,
		"/mnt/speech" :: nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	if(nsconstruct->restrictns(pcaps) == nil && sys->stat("/mnt/speech").t0 >= 0) {
		result <-= "a path grant of /mnt/speech exposed it";
		return;
	}
	result <-= "";
}

# wallet9p mounts at /mnt/wallet (migrated from /n/wallet per
# docs/NAMESPACE-LAYOUT.md, INFR-400). The wallet is one capability: only an
# exact "/mnt/wallet" grant exposes it, through restrictwallet()'s filter. A
# path beneath it grants nothing, and an exact grant with wallet9p absent
# exposes nothing and does not fail the restriction.
testRestrictNsWalletGrant(t: ref T)
{
	result := chan of string;
	r: string;
	(wok, nil) := sys->stat("/mnt/wallet");
	if(wok >= 0)
		t.log("/mnt/wallet exists (a wallet9p, or its residue): absent case not run");
	else {
		spawn walletAbsentWorker(result);
		r = <-result;
		if(r != "") {
			t.error(r);
			return;
		}
	}

	made: list of string;
	for(p := "/mnt" :: "/mnt/wallet" :: "/mnt/wallet/alice" ::
			"/mnt/wallet/alice/pay" :: nil; p != nil; p = tl p) {
		(ok, nil) := sys->stat(hd p);
		if(ok < 0) {
			fd := sys->create(hd p, Sys->OREAD, Sys->DMDIR | 8r755);
			if(fd == nil) {
				for(; made != nil; made = tl made)
					sys->remove(hd made);
				t.skip("cannot create " + hd p + " test fixture");
				return;
			}
			made = hd p :: made;
		}
	}
	spawn walletSubpathWorker(result);
	r = <-result;
	for(; made != nil; made = tl made)
		sys->remove(hd made);
	if(r != "")
		t.error(r);
}

walletAbsentWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"wallet" :: nil,
		"/mnt/wallet" :: nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (wallet granted, wallet9p absent) failed: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/mnt/wallet");
	if(ok >= 0) {
		result <-= "/mnt/wallet visible with wallet9p absent";
		return;
	}
	result <-= "";
}

walletSubpathWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"wallet" :: nil,
		"/mnt/wallet/alice/pay" :: nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (wallet subpath) failed: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/mnt/wallet");
	if(ok >= 0) {
		result <-= "a path under /mnt/wallet exposed the wallet";
		return;
	}
	result <-= "";
}

# /mnt/wsys (wmsrv window pictures, one tree per Lucifer activity) is a
# fixed-function grant: only the window tool gets it, and only its own
# activity's tree, bound over /mnt/wsys so no other activity is nameable.
WSYSA: con 41011;
WSYSB: con 41012;

testRestrictNsWsysPerActivity(t: ref T)
{
	made: list of string;
	for(p := "/mnt" :: "/mnt/wsys" ::
			"/mnt/wsys/" + string WSYSA :: "/mnt/wsys/" + string WSYSA + "/7" ::
			"/mnt/wsys/" + string WSYSB :: "/mnt/wsys/" + string WSYSB + "/9" :: nil;
			p != nil; p = tl p) {
		(ok, nil) := sys->stat(hd p);
		if(ok < 0) {
			if(sys->create(hd p, Sys->OREAD, Sys->DMDIR | 8r755) == nil) {
				t.skip("cannot create " + hd p + " test fixture");
				return;
			}
			made = hd p :: made;
		}
	}
	for(w := "/mnt/wsys/" + string WSYSA + "/7/window" ::
			"/mnt/wsys/" + string WSYSB + "/9/window" :: nil; w != nil; w = tl w) {
		if(sys->create(hd w, Sys->OWRITE, 8r644) == nil) {
			t.skip("cannot create " + hd w);
			return;
		}
		made = hd w :: made;
	}

	result := chan of string;
	spawn wsysOwnWorker(result);
	r := <-result;
	if(r == "") {
		spawn wsysGenericHiddenWorker(result);
		r = <-result;
	}

	for(; made != nil; made = tl made)
		sys->remove(hd made);
	for(a := WSYSA :: WSYSB :: nil; a != nil; a = tl a)
		sys->remove("/tmp/veltro/scratch/" + string hd a);
	if(r != "")
		t.error(r);
}

wsysOwnWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"window" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, WSYSA, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (window tool) failed: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/mnt/wsys/7/window");
	if(ok < 0) {
		result <-= "window tool cannot see its own activity's window";
		return;
	}
	for(p := "/mnt/wsys/9" :: "/mnt/wsys/" + string WSYSB ::
			"/mnt/wsys/" + string WSYSA :: nil; p != nil; p = tl p) {
		(ok, nil) = sys->stat(hd p);
		if(ok >= 0) {
			result <-= "window tool can name another activity's windows: " + hd p;
			return;
		}
	}
	result <-= "";
}

wsysGenericHiddenWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, WSYSA, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (generic tool) failed: %s", err);
		return;
	}
	(ok, nil) := sys->stat("/mnt/wsys");
	if(ok >= 0) {
		result <-= "/mnt/wsys visible to a tool without the window capability";
		return;
	}
	result <-= "";
}

# Combined /mnt grants must compose rather than replace one another.
testRestrictNsMntCombined(t: ref T)
{
	fd := sys->create("/mnt/combined", Sys->OREAD, Sys->DMDIR | 8r755);
	if(fd == nil) {
		t.skip("cannot create combined /mnt test fixture");
		return;
	}
	fd = nil;
	result := chan of string;
	spawn mntCombinedWorker(result);
	r := <-result;
	sys->remove("/mnt/combined");
	if(r != "")
		t.error(r);
}

mntCombinedWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	provider := ref NsConstruct->MCProvider("test-provider", nil, 0);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		"/mnt/combined" :: nil,
		nil,
		nil,
		0 :: 1 :: 2 :: nil,
		provider :: nil,
		0,
		0,
		-1,
		nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (combined mnt) failed: %s", err);
		return;
	}
	(combinedok, nil) := sys->stat("/mnt/combined");
	if(combinedok < 0) {
		result <-= "/mnt/combined missing from combined grant";
		return;
	}
	(mcpok, nil) := sys->stat("/mnt/mcp");
	if(mcpok < 0) {
		result <-= "/mnt/mcp missing when mcproviders is combined with another /mnt grant";
		return;
	}
	(acmeok, nil) := sys->stat("/mnt/acme");
	if(acmeok >= 0) {
		result <-= "ungranted /mnt sibling visible in combined grant";
		return;
	}
	result <-= "";
}

# mcpdeny must attenuate inside a granted MCP server without dropping sibling
# tools. This pins the defense-in-depth path used by spawn.b before MCP discovery.
testRestrictNsMcpDeny(t: ref T)
{
	base := "/mnt/mcp/codexdeny";
	mkdirp(base + "/_meta");
	writefilecontent(base + "/_meta/name", "codexdeny\n");
	mkdirp(base + "/tools/weather");
	createfile(base + "/tools/weather/call");
	mkdirp(base + "/tools/geocode");
	createfile(base + "/tools/geocode/call");

	(ok, nil) := sys->stat(base + "/tools/geocode/call");
	if(ok < 0) {
		t.skip("cannot create synthetic /mnt/mcp test fixture");
		return;
	}

	result := chan of string;
	spawn mcpDenyWorker(result);
	r := <-result;

	sys->remove(base + "/tools/geocode/call");
	sys->remove(base + "/tools/geocode");
	sys->remove(base + "/tools/weather/call");
	sys->remove(base + "/tools/weather");
	sys->remove(base + "/tools");
	sys->remove(base + "/_meta/name");
	sys->remove(base + "/_meta");
	sys->remove(base);

	if(r != "")
		t.error(r);
}

mcpDenyWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		"/mnt/mcp/codexdeny" :: nil,
		nil,
		nil,
		0 :: 1 :: 2 :: nil,
		nil,
		0,
		0,
		-1,
		nil,
		"geocode" :: nil
	, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (mcpdeny) failed: %s", err);
		return;
	}

	(weatherok, nil) := sys->stat("/mnt/mcp/codexdeny/tools/weather/call");
	if(weatherok < 0) {
		result <-= "mcpdeny hid an allowed MCP tool";
		return;
	}
	(geocodeok, nil) := sys->stat("/mnt/mcp/codexdeny/tools/geocode/call");
	if(geocodeok >= 0) {
		result <-= "mcpdeny left a denied MCP tool call path visible";
		return;
	}
	(acmeok, nil) := sys->stat("/mnt/acme");
	if(acmeok >= 0) {
		result <-= "mcpdeny grant leaked an unrelated /mnt sibling";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 6: RestrictNs - Concurrent
# Verifies concurrent restrictns calls don't race
# ============================================================================
testRestrictNsRace(t: ref T)
{
	done := chan of int;
	errors := chan of string;
	nthreads := 3;

	for(i := 0; i < nthreads; i++)
		spawn raceWorker(done, errors);

	# Collect results
	errs: list of string;
	for(i = 0; i < nthreads; i++) {
		alt {
		e := <-errors =>
			errs = e :: errs;
		<-done =>
			;
		}
	}

	t.assert(errs == nil, "all concurrent restrictns calls should succeed");
	for(; errs != nil; errs = tl errs)
		t.log(hd errs);
}

raceWorker(done: chan of int, errors: chan of string)
{
	# Each worker forks its own namespace
	sys->pctl(Sys->FORKNS, nil);

	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		nil,
		nil,
		nil,
		0 :: 1 :: 2 :: nil,
		nil,
		0,
		0,
		-1,
		nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil)
		errors <-= sys->sprint("restrictns race failed: %s", err);
	else
		done <-= 1;
}

# ============================================================================
# Test 7: VerifyNs - Catches Violations
# Verifies that verifyns() detects expected paths
# ============================================================================
testVerifyNs(t: ref T)
{
	result := chan of string;
	spawn verifyNsWorker(result);

	r := <-result;
	if(r != "")
		t.error(r);
}

verifyNsWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Seed representative privileged control files before restriction. The
	# shared verifier must prove restriction hides real pre-existing controls,
	# not just paths absent from the test namespace.  They are made in a
	# scratch tree bound before the root, in this worker's namespace only:
	# made in place they were files in the host tree (the emulator's root),
	# left there for later tests to take for mounted servers.
	if((err := scratchroot("/tool" :: "/mnt/toolctl" :: "/mnt/msg" :: nil)) != nil) {
		result <-= err;
		return;
	}
	createfile("/tool/ctl");
	createfile("/mnt/toolctl/ctl");
	createfile("/mnt/msg/status");
	createfile("/mnt/msg/ctl");
	createfile("/mnt/msg/pending");
	createfile("/mnt/msg/approve");
	createfile("/mnt/msg/deny");

	# Apply restrictions first
	caps := ref NsConstruct->Capabilities(
		nil, "/mnt/msg" :: nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);

	err = nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	# Verify with expected paths
	expected := "/dis/lib" :: "/dev/cons" :: "/mnt/msg/status" :: nil;
	verr := nsconstruct->verifyns(expected);
	if(verr != nil) {
		result <-= sys->sprint("verifyns failed: %s", verr);
		return;
	}

	# Verify with a missing expected path should fail
	bad := "/nonexistent/path" :: nil;
	verr = nsconstruct->verifyns(bad);
	if(verr == nil) {
		result <-= "verifyns should fail for missing expected path";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 8: Audit Log
# Verifies that emitauditlog writes correct audit log
# ============================================================================
testAuditLog(t: ref T)
{
	# Emit an audit log
	nsconstruct->emitauditlog("test-audit", "restrictdir /dis" :: "restrictdir /dev" :: nil);

	# Read audit log
	auditpath := "/tmp/.veltro-ns/audit/test-audit.ns";
	fd := sys->open(auditpath, Sys->OREAD);
	if(fd == nil) {
		t.error("cannot open audit log");
		return;
	}

	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	fd = nil;

	if(n <= 0) {
		t.error("audit log is empty");
		return;
	}

	content := string buf[0:n];

	# Verify audit log has header
	t.assert(contains(content, "Veltro Namespace Audit"),
		"audit log should have header");

	# Verify audit log has ID
	t.assert(contains(content, "test-audit"),
		"audit log should contain ID");

	# Verify audit log has operations
	t.assert(contains(content, "restrictdir"),
		"audit log should contain restriction operations");

	# Clean up
	sys->remove(auditpath);
}

# ============================================================================
# Test 9: RestrictDir - Nonexistent Items in Allowed List
# Verifies that restrictdir() gracefully skips items that don't exist
# ============================================================================
testRestrictDirMissing(t: ref T)
{
	result := chan of string;
	spawn restrictDirMissingWorker(result);

	r := <-result;
	if(r != "")
		t.error(r);
}

restrictDirMissingWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	testdir := "/tmp/veltro/test-missing";
	mkdirp(testdir);
	createfile(testdir + "/exists.txt");

	# Allow "exists.txt" and "nonexistent.txt"
	err := nsconstruct->restrictdir(testdir, "exists.txt" :: "nonexistent.txt" :: nil, 0);
	if(err != nil) {
		result <-= sys->sprint("restrictdir should not fail for missing items: %s", err);
		return;
	}

	# Verify existing item is still visible
	(ok, nil) := sys->stat(testdir + "/exists.txt");
	if(ok < 0) {
		result <-= "exists.txt should be visible";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 10: TmpWritable
# Verifies that /tmp is writable after restrictns (MCREATE on shadow bind).
# This was broken before: restrictdir used MREPL only, forbidding creates.
# ============================================================================
testTmpWritable(t: ref T)
{
	result := chan of string;
	spawn tmpWritableWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

tmpWritableWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	caps := ref NsConstruct->Capabilities(
		"write" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	# Try creating a file under /tmp/veltro/scratch/
	testfile := "/tmp/veltro/scratch/mcreate_test.txt";
	fd := sys->create(testfile, Sys->OWRITE, 8r644);
	if(fd == nil) {
		result <-= sys->sprint("cannot create file under /tmp after restrictns: %r");
		return;
	}
	sys->fprint(fd, "mcreate test\n");
	fd = nil;

	# Verify file is readable
	(ok, nil) := sys->stat(testfile);
	if(ok < 0) {
		result <-= "created file not visible under /tmp/veltro";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 11: ExecGrantsShDis
# Verifies that "exec" in caps.tools grants /dis/sh.dis without shellcmds.
# The exec tool requires sh.dis to run shell commands.
# ============================================================================
testExecGrantsShDis(t: ref T)
{
	result := chan of string;
	spawn execGrantsShDisWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

execGrantsShDisWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# exec in tools, shellcmds=nil — exec detection should still add sh.dis
	caps := ref NsConstruct->Capabilities(
		"read" :: "exec" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	# sh.dis must be accessible for exec tool to spawn a shell
	(shok, nil) := sys->stat("/dis/sh.dis");
	if(shok < 0) {
		result <-= "exec in caps.tools should grant /dis/sh.dis";
		return;
	}

	# Standard commands are NOT granted — exec provides sh.dis only
	# (commands like date.dis require shellcmds= to be explicit)

	result <-= "";
}

# ============================================================================
# Test 12: PathsExposure
# Verifies that caps.paths exposes the specified /n/local/ subtree and
# that paths outside the grant are NOT accessible.
# Skipped if /n/local is not available (headless test environment).
# ============================================================================
testPathsExposure(t: ref T)
{
	# Check if /n/local exists — required for this test
	(nlok, nil) := sys->stat("/n/local");
	if(nlok < 0) {
		t.skip("/n/local not available — skipping path exposure test");
		return;
	}

	# Mounted and empty: there is no host file system behind it (the
	# native kernel's /n/local is a mount point and nothing more), so
	# there is no entry to grant.
	lfd := sys->open("/n/local", Sys->OREAD);
	if(lfd != nil) {
		(ln, nil) := sys->dirread(lfd);
		lfd = nil;
		if(ln <= 0) {
			t.skip("/n/local is empty (no host file system) — skipping path exposure test");
			return;
		}
	}

	result := chan of string;
	spawn pathsExposureWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

pathsExposureWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Find the first entry in /n/local to use as a grant target.
	# /n/local maps the host filesystem; content varies by machine.
	# We use whatever entry exists rather than assuming a specific name.
	fd := sys->open("/n/local", Sys->OREAD);
	if(fd == nil) {
		result <-= "cannot open /n/local";
		return;
	}
	(n, dirs) := sys->dirread(fd);
	fd = nil;
	if(n <= 0) {
		result <-= "/n/local is empty — cannot run path grant test";
		return;
	}
	grantname := dirs[0].name;
	grantpath := "/n/local/" + grantname;

	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		grantpath :: nil,
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns with paths failed: %s", err);
		return;
	}

	# Granted path must be accessible after restriction
	(tok, nil) := sys->stat(grantpath);
	if(tok < 0) {
		result <-= sys->sprint("%s should be accessible after path grant", grantpath);
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 13: NodevsBlocksDeviceAttach
# Verifies pctl(NODEVS) blocks attach of devices outside the |esDa kernel
# allowlist. Runtime ground-truth for the SECURITY.md "NODEVS short-term
# fix" applied at the top-level FORKNS sites (veltro.b:168,
# tools9p.b:644). Without this gate, a tool or exec
# invocation could sys->bind("#sfactotum", ...) and reach factotum
# regardless of path-based restriction (kernel gate at
# emu/port/chan.c:1041-1051).
# ============================================================================
testNodevsBlocksDeviceAttach(t: ref T)
{
	result := chan of string;
	spawn nodevsWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

nodevsWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Baseline: without NODEVS, bind on #p (proc device, not in |esDa)
	# should succeed. Establishes that the second bind failing is the
	# NODEVS gate, not "device unavailable" or some unrelated error.
	pos := "/tmp/nodevs-test-positive";
	sys->create(pos, Sys->OREAD, Sys->DMDIR | 8r700);
	rc1 := sys->bind("#p", pos, Sys->MREPL);
	if(rc1 < 0) {
		result <-= sys->sprint("baseline: bind(#p) failed without NODEVS: %r");
		return;
	}

	# Apply the gate.
	sys->pctl(Sys->NODEVS, nil);

	# With NODEVS set, bind on #p must fail: 'p' is not in the |esDa
	# allowlist at emu/port/chan.c:1050.
	neg := "/tmp/nodevs-test-negative";
	sys->create(neg, Sys->OREAD, Sys->DMDIR | 8r700);
	rc2 := sys->bind("#p", neg, Sys->MREPL);
	if(rc2 >= 0) {
		result <-= "bind(#p) succeeded after NODEVS — kernel gate did not fire";
		return;
	}

	# Also verify the SECURITY.md exemplar: #sfactotum (subspec of #s).
	# Even with #s itself in |esDa, the kernel disallows subspecs when
	# nodevs is set: r == 's' && genbuf[n] != '\0' triggers Enoattach.
	neg2 := "/tmp/nodevs-test-factotum";
	sys->create(neg2, Sys->OREAD, Sys->DMDIR | 8r700);
	rc3 := sys->bind("#sfactotum", neg2, Sys->MREPL);
	if(rc3 >= 0) {
		result <-= "bind(#sfactotum) succeeded after NODEVS — subspec gate did not fire";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 14: ToolCtlHidden
# Verifies restrictns() removes the generic /tool/ctl mutator from the agent
# view while preserving tool directories and the narrow /tool/provision path
# when task delegation is granted.
# ============================================================================
testToolCtlHidden(t: ref T)
{
	result := chan of string;
	spawn toolCtlHiddenWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

toolCtlHiddenWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Build a synthetic /tool tree so restrictns() can exercise its allowlist
	# behavior without requiring a running tools9p instance.
	if((serr := scratchroot("/tool" :: nil)) != nil) {
		result <-= serr;
		return;
	}
	createfile("/tool/tools");
	createfile("/tool/grantable");
	createfile("/tool/help");
	createfile("/tool/_registry");
	createfile("/tool/ctl");
	createfile("/tool/paths");
	createfile("/tool/budget");
	createfile("/tool/activity");
	createfile("/tool/provision");
	mkdirp("/tool/read");
	mkdirp("/tool/task");

	caps := ref NsConstruct->Capabilities(
		"read" :: "task" :: nil,
		nil, nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);

	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	(ctlok, nil) := sys->stat("/tool/ctl");
	if(ctlok >= 0) {
		result <-= "/tool/ctl should be hidden after restrictns";
		return;
	}

	(provok, nil) := sys->stat("/tool/provision");
	if(provok < 0) {
		result <-= "/tool/provision should remain visible for task delegation";
		return;
	}

	(grantok, nil) := sys->stat("/tool/grantable");
	if(grantok < 0) {
		result <-= "/tool/grantable should remain visible for delegation planning";
		return;
	}

	(readok, nil) := sys->stat("/tool/read");
	if(readok < 0) {
		result <-= "/tool/read should remain visible after restrictns";
		return;
	}

	(taskok, nil) := sys->stat("/tool/task");
	if(taskok < 0) {
		result <-= "/tool/task should remain visible after restrictns";
		return;
	}

	result <-= "";
}

# ============================================================================
# Test 15: InvalidGrantPathsRejected
# Verifies traversal-shaped capability paths fail before namespace mutation.
# A tools9p caller must not be able to force restrictns() to abort midway,
# because tools execute after restrictns() and a partial namespace can leave
# root-level project paths visible.
# ============================================================================
testInvalidGrantPathsRejected(t: ref T)
{
	result := chan of string;
	spawn invalidGrantPathsWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

invalidGrantPathsWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	bad := array[] of {
		"/mnt",
		"/chan",
		"/chan/snarf",
		"/fd",
		"/fd/0",
		"/usr",
		"/usr/inferno/keyring",
		"/usr/inferno/secstore",
		"/mnt/toolctl.7",
		"/tool.7",
		"/MNT",
		"/Mnt/msg/approve",
		"/CHAN",
		"/FD/0",
		"/tmp/veltro/COW",
		"/",
		"/n/local/project/../secret",
		"/n/local/project/./secret",
		"/n/local/project//secret",
		"/n/local/project/type=tool",
		"n/local/project",
	};

	for(i := 0; i < len bad; i++) {
		caps := ref NsConstruct->Capabilities(
			"read" :: nil,
			bad[i] :: nil,
			nil, nil,
			0 :: 1 :: 2 :: nil,
			nil, 0, 0, -1, nil
		, nil, nil);
		err := nsconstruct->restrictns(caps);
		if(err == nil) {
			result <-= "restrictns accepted invalid grant path: " + bad[i];
			return;
		}
	}

	result <-= "";
}

testInvalidCapabilityNamesRejected(t: ref T)
{
	result := chan of string;
	spawn invalidCapabilityNamesWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

invalidCapabilityNamesWorker(result: chan of string)
{
	bad := array[] of {
		"../read",
		"wm/shell",
		"read,list",
		"read tool",
		".",
		"..",
	};

	for(i := 0; i < len bad; i++) {
		one := chan of string;
		spawn invalidCapabilityNameOne(bad[i], 1, one);
		r := <-one;
		if(r != "") {
			result <-= r;
			return;
		}
		one = chan of string;
		spawn invalidCapabilityNameOne(bad[i], 0, one);
		r = <-one;
		if(r != "") {
			result <-= r;
			return;
		}
	}

	result <-= "";
}

invalidCapabilityNameOne(name: string, toolname: int, result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	tools := "read" :: nil;
	shellcmds: list of string;
	if(toolname)
		tools = name :: nil;
	else {
		tools = "exec" :: nil;
		shellcmds = name :: nil;
	}

	caps := ref NsConstruct->Capabilities(
		tools,
		nil,
		shellcmds,
		nil,
		0 :: 1 :: 2 :: nil,
		nil,
		0,
		0,
		-1,
		nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err == nil) {
		if(toolname)
			result <-= "restrictns accepted invalid tool name: " + name;
		else
			result <-= "restrictns accepted invalid shell command name: " + name;
		return;
	}

	result <-= "";
}

testPrivilegedGrantPathsRejected(t: ref T)
{
	result := chan of string;
	spawn privilegedGrantPathsWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

privilegedGrantPathsWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	bad := array[] of {
		"/mnt/ui",
		"/mnt/ui/activity/0/conversation/ctl",
		"/mnt/ui/activity/0/context",
		"/mnt/ui/activity/0/presentation",
		"/mnt/factotum",
		"/mnt/factotum/ctl",
		"/mnt/cal",
		"/mnt/cal/ctl",
		"/mnt/cal/accounts",
		"/mnt/cal/accounts/alice",
		"/mnt/cal/accounts/alice/ctl",
		"/mnt/slack",
		"/mnt/slack/ctl",
		"/mnt/slack/work",
		"/mnt/slack/work/channels",
		"/mnt/slack/work/dm",
		"/llm",
		"/llm/ctl",
		"/mnt/audit",
		"/mnt/audit/ctl",
		"/mnt/audit/chain",
		"/mnt/matrix",
		"/mnt/matrix/composition",
		"/mnt/wsys",
		"/mnt/wsys/0",
		"/mnt/wsys/0/1/window",
		"/n/git",
		"/n/git/ctl",
		"/mnt/vision",
		"/mnt/vision/clone",
		"/mnt/vision/0/ctl",
		"/mnt/web",
		"/mnt/web/clone",
		"/n/web",
		"/n/web/clone",
		"/mnt/wiki",
		"/mnt/wiki/new",
		"/mnt/wikia",
		"/mnt/wikia/ctl",
		"/n/wikia",
		"/n/wikia/ctl",
		"/mnt/keys",
		"/mnt/keys/alice/secret",
		"/mnt/keysrv",
		"/mnt/keysrv/secret",
		"/mnt/registry",
		"/mnt/registry/new",
		"/mnt/video",
		"/mnt/video/0/ctl",
		"/phone",
		"/phone/sms",
		"/mnt/msg/ctl",
		"/mnt/msg/ctl/session",
		"/mnt/wallet/alice/ctl",
		"/mnt/wallet/alice/ctl/session",
		"/mnt/wallet/alice/sign",
		"/n/wallet/alice/ctl",
		"/n/wallet/ctl",
		"/mnt/mail/accounts/alice/compose",
		"/mnt/mail/accounts/alice/boxes/INBOX/1/draft-reply",
		"/mnt/cal/ctl",
		"/mnt/cal/alerts",
		"/mnt/cal/pending",
		"/mnt/cal/approve",
		"/mnt/cal/deny",
		"/mnt/cal/accounts/local/ctl",
		"/mnt/mailro",
		"/mnt/mailro/accounts",
		"/tmp/veltro/.ns",
		"/tmp/veltro/cow",
		"/tmp/veltro/tasks",
		"/tmp/veltro/browser",
		"/mnt/charon",
		"/mnt/charon/ctl",
		"/mnt/editor",
		"/mnt/shell",
		"/mnt/fractal",
		"/mnt/man",
	};

	for(i := 0; i < len bad; i++) {
		caps := ref NsConstruct->Capabilities(
			"read" :: nil,
			bad[i] :: nil,
			nil, nil,
			0 :: 1 :: 2 :: nil,
			nil, 0, 0, -1, nil
		, nil, nil);
		err := nsconstruct->restrictns(caps);
		if(err == nil) {
			result <-= "restrictns accepted privileged grant path: " + bad[i];
			return;
		}
	}

	result <-= "";
}

# ============================================================================
# Calendar tool derived grant: the `calendar` tool exposes exactly the
# read-only query files of /mnt/cal; control surfaces and the reminder
# stream stay invisible.
# ============================================================================
# Whether a test's fixture can be made beneath dir.  It cannot where the
# directory is a server's that makes no files: the native kernel's /mnt
# is mntgen(4), which answers every name with an empty directory to
# mount on and refuses a create.
canseed(dir: string): int
{
	mkdirp(dir);
	p := dir + "/.seed-probe";
	fd := sys->create(p, Sys->OWRITE, 8r644);
	if(fd == nil)
		return 0;
	fd = nil;
	sys->remove(p);
	return 1;
}

testRestrictNsCalendarTool(t: ref T)
{
	if(!canseed("/mnt/cal")) {
		t.skip("cannot create /mnt/cal test fixture");
		return;
	}
	result := chan of string;
	spawn calendarToolWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

calendarToolWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	# Seed a representative /mnt/cal before restriction.
	mkdirp("/mnt/cal");
	createfile("/mnt/cal/ctl");
	createfile("/mnt/cal/today");
	createfile("/mnt/cal/upcoming");
	createfile("/mnt/cal/alerts");
	createfile("/mnt/cal/draft");
	createfile("/mnt/cal/pending");
	createfile("/mnt/cal/approve");
	createfile("/mnt/cal/deny");
	mkdirp("/mnt/cal/accounts");
	mkdirp("/mnt/cal/accounts/local");
	createfile("/mnt/cal/accounts/local/ctl");

	caps := ref NsConstruct->Capabilities(
		"calendar" :: nil,        # tool name derives the grant
		nil,                      # no explicit paths
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (calendar tool) failed: %s", err);
		return;
	}

	(tok, nil) := sys->stat("/mnt/cal/today");
	if(tok < 0) {
		result <-= "/mnt/cal/today should be visible to the calendar tool";
		return;
	}
	(uok, nil) := sys->stat("/mnt/cal/upcoming");
	if(uok < 0) {
		result <-= "/mnt/cal/upcoming should be visible to the calendar tool";
		return;
	}
	(cok, nil) := sys->stat("/mnt/cal/ctl");
	if(cok >= 0) {
		result <-= "/mnt/cal/ctl must NOT be visible to the calendar tool";
		return;
	}
	(aok, nil) := sys->stat("/mnt/cal/alerts");
	if(aok >= 0) {
		result <-= "/mnt/cal/alerts must NOT be visible to the calendar tool";
		return;
	}
	# It proposes events through draft; the user's verdict on them
	# (pending, approve, deny) is not the tool's.
	(dok, nil) := sys->stat("/mnt/cal/draft");
	if(dok < 0) {
		result <-= "/mnt/cal/draft should be visible to the calendar tool";
		return;
	}
	for(v := "pending" :: "approve" :: "deny" :: nil; v != nil; v = tl v) {
		(vok, nil) := sys->stat("/mnt/cal/" + hd v);
		if(vok >= 0) {
			result <-= "/mnt/cal/" + hd v + " must NOT be visible to the calendar tool";
			return;
		}
	}
	(acok, nil) := sys->stat("/mnt/cal/accounts");
	if(acok >= 0) {
		result <-= "/mnt/cal/accounts must NOT be visible to the calendar tool";
		return;
	}

	result <-= "";
}

# ============================================================================
# Mail tool derived grant: the `mail` tool is given mail9p's read-only
# view (/mnt/mailro) bound over /mnt/mail, never the full tree: no root
# ctl, no compose, no draft-reply.  With no view mounted it gets nothing.
# ============================================================================
testRestrictNsMailTool(t: ref T)
{
	if(!canseed("/mnt/mail") || !canseed("/mnt/mailro")) {
		t.skip("cannot create /mnt/mail test fixture");
		return;
	}
	result := chan of string;
	spawn mailToolWorker(result, 1);
	r := <-result;
	if(r != "")
		t.error(r);
	spawn mailToolWorker(result, 0);
	r = <-result;
	if(r != "")
		t.error(r);
}

mailToolWorker(result: chan of string, view: int)
{
	sys->pctl(Sys->FORKNS, nil);

	# The full tree, as mail9p serves /mnt/mail
	mkdirp("/mnt/mail");
	createfile("/mnt/mail/ctl");
	mkdirp("/mnt/mail/accounts/alice/boxes/INBOX/101");
	createfile("/mnt/mail/accounts/alice/ctl");
	createfile("/mnt/mail/accounts/alice/compose");
	createfile("/mnt/mail/accounts/alice/boxes/INBOX/101/draft-reply");
	createfile("/mnt/mail/accounts/alice/boxes/INBOX/101/subject");
	if(view) {
		# and the read-only view, as mail9p -r serves /mnt/mailro
		mkdirp("/mnt/mailro/accounts/alice/boxes/INBOX/101");
		createfile("/mnt/mailro/accounts/alice/ctl");
		createfile("/mnt/mailro/accounts/alice/boxes/INBOX/101/subject");
	} else {
		removetree("/mnt/mailro");
		(rok, nil) := sys->stat("/mnt/mailro");
		if(rok >= 0) {
			result <-= "could not remove /mnt/mailro for the no-view case";
			return;
		}
	}

	caps := ref NsConstruct->Capabilities(
		"mail" :: nil,
		nil,
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (mail tool) failed: %s", err);
		return;
	}

	(sok, nil) := sys->stat("/mnt/mail/accounts/alice/boxes/INBOX/101/subject");
	if(view && sok < 0) {
		result <-= "the mail tool should read a message through the view";
		return;
	}
	if(!view && sok >= 0) {
		result <-= "with no read-only view the mail tool must get no /mnt/mail";
		return;
	}
	hidden := array[] of {
		"/mnt/mail/ctl",
		"/mnt/mail/accounts/alice/compose",
		"/mnt/mail/accounts/alice/boxes/INBOX/101/draft-reply",
		"/mnt/mailro",
	};
	for(k := 0; k < len hidden; k++) {
		(hok, nil) := sys->stat(hidden[k]);
		if(hok >= 0) {
			result <-= hidden[k] + " must NOT be visible to the mail tool";
			return;
		}
	}
	result <-= "";
}

testSafeGrantPathsAccepted(t: ref T)
{
	result := chan of string;
	spawn safeGrantPathsWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

safeGrantPathsWorker(result: chan of string)
{
	good := array[] of {
		"/tmp",
		"/tmp/veltro/scratch",
		"/mnt/msg",
		"/mnt/msg/draft",
		"/mnt/slack/work/event",
		"/mnt/slack/work/channels/ops/feed",
		"/mnt/slack/work/dm/alice/post",
	};

	for(i := 0; i < len good; i++) {
		one := chan of string;
		spawn safeGrantPathOne(good[i], one);
		r := <-one;
		if(r != "") {
			result <-= r;
			return;
		}
	}

	result <-= "";
}

safeGrantPathOne(path: string, result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);

	if((serr := scratchroot("/mnt/msg" :: "/mnt/slack" :: nil)) != nil) {
		result <-= serr;
		return;
	}
	createfile("/mnt/msg/status");
	createfile("/mnt/msg/draft");
	mkdirp("/tmp/veltro/scratch");
	mkdirp("/mnt/slack/work/channels/ops");
	mkdirp("/mnt/slack/work/dm/alice");
	createfile("/mnt/slack/work/event");
	createfile("/mnt/slack/work/channels/ops/feed");
	createfile("/mnt/slack/work/dm/alice/post");

	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		path :: nil,
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= "restrictns rejected safe grant path " + path + ": " + err;
		return;
	}

	result <-= "";
}

# A path that treats an existing file as a directory must fail closed. Otherwise
# recursive restriction can expose the parent file after the deeper bind fails.
testInvalidGrantTypeRejected(t: ref T)
{
	result := chan of string;
	spawn invalidGrantTypeWorker(result);
	r := <-result;
	if(r != "")
		t.error(r);
}

invalidGrantTypeWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil,
		"/appl/veltro/veltro.b/subpath" :: nil,
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err == nil) {
		result <-= "restrictns accepted a grant below a regular file";
		return;
	}
	result <-= "";
}


# ============================================================================
# Test 16: StagedWriteManifest
# Verifies the staged-write backend contract that writable granted paths are
# surfaced as perm=cow in the namespace manifest when writepaths + actid are
# present. Full cowfs lifecycle tests still live separately because mounted
# cowfs servers do not yet tear down cleanly inside the Limbo unit runner.
# ============================================================================
testStagedWriteOverlay(t: ref T)
{
	base := "/tmp/veltro/cowgrant";
	mkdirp(base);
	writefilecontent(base + "/file.txt", "original\n");
	manifest := "/tmp/veltro/.ns/test-manifest-cow";
	sys->remove(manifest);

	caps := ref NsConstruct->Capabilities(
		"write" :: nil,
		base :: nil,
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil,
		0,
		0,
		41,
		base :: nil
	, nil, nil);

	nsconstruct->emitmanifest(caps, nsconstruct->openmanifest(manifest));
	mdata := readfilecontent(manifest);
	t.assert(contains(mdata, "path=" + base), "manifest includes writable granted path");
	t.assert(contains(mdata, "perm=cow"), "manifest marks writable path as cow");
	t.assertseq(readfilecontent(base + "/file.txt"), "original\n",
		"manifest generation does not mutate the underlying file");
}

testDirectWriteManifest(t: ref T)
{
	done := chan of string;
	spawn directwritemanifest(t, done);
	if((err := <-done) != nil)
		t.error(err);
}

directwritemanifest(t: ref T, done: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	{
		directwritemanifest1(t);
	} exception e {
	"*" =>
		done <-= "exception: " + e;
		return;
	}
	done <-= nil;
}

directwritemanifest1(t: ref T)
{
	if((err := scratchroot("/mnt/msg" :: nil)) != nil) {
		t.error(err);
		return;
	}
	writefilecontent("/mnt/msg/draft", "");
	manifest := "/tmp/veltro/.ns/test-manifest-direct";
	sys->remove(manifest);
	caps := ref NsConstruct->Capabilities(
		"write" :: nil,
		"/mnt/msg/draft" :: nil,
		nil, nil,
		0 :: 1 :: 2 :: nil,
		nil, 0, 0, 42,
		"/mnt/msg/draft" :: nil
	, nil, nil);
	nsconstruct->emitmanifest(caps, nsconstruct->openmanifest(manifest));
	mdata := readfilecontent(manifest);
	t.assert(contains(mdata, "path=/mnt/msg/draft"), "manifest includes transactional endpoint");
	t.assert(contains(mdata, "path=/mnt/msg/draft label=mnt/msg/draft perm=rw"),
		"manifest marks transactional endpoint as direct rw");
}

# ============================================================================
# Helpers
# ============================================================================

# Create directory with parents
removetree(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil) {
		for(;;) {
			(n, d) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				if(d[i].mode & Sys->DMDIR)
					removetree(path + "/" + d[i].name);
				else
					sys->remove(path + "/" + d[i].name);
		}
	}
	sys->remove(path);
}

mkdirp(path: string)
{
	(ok, nil) := sys->stat(path);
	if(ok >= 0)
		return;

	# Find parent
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			mkdirp(path[0:i]);
			break;
		}
	}

	sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
}

setmode(path: string, mode: int)
{
	d := sys->nulldir;
	d.mode = mode;
	sys->wstat(path, d);
}

# Create an empty file
# A scratch tree, with dirs made in it, bound before the root of the
# calling process's namespace (which must be its own): fixtures made in
# it are not files in the host tree, the emulator's root, left behind
# for later tests to take for mounted servers.  The result is nil, or
# why it could not be.
scratchroot(dirs: list of string): string
{
	fix := sys->sprint("/tmp/veltro_security.%d", sys->pctl(0, nil));
	for(; dirs != nil; dirs = tl dirs)
		mkdirp(fix + hd dirs);
	if(sys->bind(fix, "/", Sys->MBEFORE|Sys->MCREATE) < 0)
		return sys->sprint("bind %s before /: %r", fix);
	return nil;
}

createfile(path: string)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd != nil)
		fd = nil;
}

writefilecontent(path, content: string)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		return;
	sys->fprint(fd, "%s", content);
	fd = nil;
}

readfilecontent(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	fd = nil;
	if(n <= 0)
		return "";
	return string buf[0:n];
}

# Check if string contains substring
contains(s, sub: string): int
{
	if(len sub > len s)
		return 0;
	for(i := 0; i <= len s - len sub; i++) {
		if(s[i:i+len sub] == sub)
			return 1;
	}
	return 0;
}


# ============================================================================
# Environment allowlist
# Verifies inherited secrets are hidden while VELTRO_SESSION remains available.
# ============================================================================
testEnvironmentAllowlist(t: ref T)
{
	(oldok, nil) := sys->stat("/env/VELTRO_SESSION");
	oldsession := readfilecontent("/env/VELTRO_SESSION");
	writefilecontent("/env/VELTRO_SESSION", "/tmp/veltro/test-session");
	writefilecontent("/env/INFERNODE_NS_CANARY", "synthetic-secret-canary");

	result := chan of string;
	spawn environmentAllowlistWorker(result);
	r := <-result;

	sys->remove("/env/INFERNODE_NS_CANARY");
	if(oldok >= 0)
		writefilecontent("/env/VELTRO_SESSION", oldsession);
	else
		sys->remove("/env/VELTRO_SESSION");

	if(r != "")
		t.error(r);
}


# ============================================================================
# Baseline capability surface
# Pins the intentional residual authority in /dev, /dis, /prog and /lib.
# A campaign PASS is not this contract: these assertions inspect the namespace
# deterministically and verify that the retained code/config views cannot
# be written.  A process's own ctl is its own; another's is not.
# ============================================================================
testBaselineCapabilitySurface(t: ref T)
{
	result := chan of string;
	parentpid := sys->pctl(0, nil);
	spawn baselineCapabilityWorker(result, parentpid);
	r := <-result;
	if(r != "")
		t.error(r);
	# the owner's process is not a confined one's to stop: seen where
	# /prog is whole (the spawn tool's call)
	spawn otherCtlWorker(result, parentpid);
	r = <-result;
	if(r != "")
		t.error(r);
}

baselineCapabilityWorker(result: chan of string, parentpid: int)
{
	selfpid := sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	if(!samenames(lsnames("/dev"), "cons" :: "null" :: "time" :: "user" :: nil)) {
		result <-= "/dev contains authority outside cons, null, time and user";
		return;
	}
	if(!samenames(lsnames("/dis"), "lib" :: "veltro" :: nil)) {
		result <-= "/dis contains an ungranted top-level executable or tree";
		return;
	}
	if(!samenames(lsnames("/dis/veltro/tools"), "read.dis" :: nil)) {
		result <-= "/dis/veltro/tools contains an ungranted tool module";
		return;
	}
	if(!samenames(lsnames("/lib"), "certs" :: "veltro" :: nil)) {
		result <-= "/lib contains a tree outside certs and veltro";
		return;
	}
	if(!samenames(lsnames("/prog"), string selfpid :: nil)) {
		result <-= "/prog is not restricted to the current tool process";
		return;
	}
	(parentok, nil) := sys->stat(sys->sprint("/prog/%d/ns", parentpid));
	if(parentok >= 0) {
		result <-= "/prog exposes the parent namespace";
		return;
	}

	devs := array[] of {
		"/dev/time",
		"/dev/user",
	};
	for(i := 0; i < len devs; i++) {
		fd := sys->open(devs[i], Sys->OWRITE);
		if(fd != nil && sys->fprint(fd, "0") >= 0) {
			result <-= "baseline capability accepted a write: " + devs[i];
			return;
		}
	}
	# The tree's own files are only opened: a write that got through
	# would be the tool's module or the agent's prompt gone, for this
	# test and every one after it (it was, on a host whose file system
	# does not hold none to the files' owner).
	files := array[] of {
		"/dis/veltro/tools/read.dis",
		"/lib/veltro/system.txt",
	};
	for(i = 0; i < len files; i++) {
		if(sys->open(files[i], Sys->OWRITE) != nil || sys->open(files[i], Sys->ORDWR) != nil) {
			result <-= "baseline capability opens for writing: " + files[i];
			return;
		}
	}
	# its own process is its own to stop
	if(sys->open(sys->sprint("/prog/%d/ctl", selfpid), Sys->OWRITE) == nil) {
		result <-= sys->sprint("a confined process cannot open its own ctl: %r");
		return;
	}

	(keyok, nil) := sys->stat("/lib/veltro/keys/ns-secret-canary");
	if(keyok >= 0) {
		result <-= "/lib/veltro exposes protected key material";
		return;
	}
	result <-= "";
}


# ============================================================================
# Concurrent live-shadow containment
# Every worker holds its completed restricted namespace at a barrier, ensuring
# other workers' physical shadow trees are live during direct and parent-walk
# probes. This covers the concurrency condition absent from the INFR-470 serial
# traversal regression.
# ============================================================================
testConcurrentShadowContainment(t: ref T)
{
	nworkers := 4;
	mkdirp(TRAVERSAL_PROBE);
	createfile(TRAVERSAL_PROBE + "/marker");
	ready := chan of int;
	probe := chan[nworkers] of int;
	results := chan of string;
	for(i := 0; i < nworkers; i++)
		spawn concurrentShadowWorker(ready, probe, results, 42000 + i);
	for(i = 0; i < nworkers; i++)
		<-ready;
	for(i = 0; i < nworkers; i++)
		probe <-= 1;
	for(i = 0; i < nworkers; i++) {
		r := <-results;
		if(r != "")
			t.error(r);
	}
	sys->remove(TRAVERSAL_PROBE + "/marker");
	sys->remove(TRAVERSAL_PROBE);
}

concurrentShadowWorker(ready, probe: chan of int, results: chan of string,
	actid: int)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, TRAVERSAL_PROBE :: nil, nil, nil,
		0 :: 1 :: 2 :: nil, nil, 0, 0, actid, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		ready <-= 1;
		results <-= sys->sprint("restrictns failed: %s", err);
		return;
	}
	ready <-= 1;
	<-probe;

	if(hasname(lsnames("/tmp"), ".veltro-ns") ||
	   hasname(lsnames("/tmp/.veltro-ns"), "shadow") ||
	   hasname(lsnames(TRAVERSAL_PROBE + "/../../.."), ".veltro-ns") ||
	   hasname(lsnames(TRAVERSAL_PROBE + "/../../../.veltro-ns"), "shadow")) {
		results <-= "concurrent restricted worker exposed live shadow backing";
		return;
	}
	results <-= "";
}

environmentAllowlistWorker(result: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	if(readfilecontent("/env/VELTRO_SESSION") != "/tmp/veltro/test-session") {
		result <-= "VELTRO_SESSION should remain visible after restriction";
		return;
	}
	(secretok, nil) := sys->stat("/env/INFERNODE_NS_CANARY");
	if(secretok >= 0) {
		result <-= "inherited environment secret remains visible";
		return;
	}
	# its own to write (a call's is a copy: NEWENV), not to add to
	if(sys->create("/env/INFERNODE_NS_NEW", Sys->OWRITE, 8r600) != nil) {
		result <-= "a confined program could make an environment variable";
		return;
	}
	result <-= "";
}

otherCtlWorker(result: chan of string, parentpid: int)
{
	sys->pctl(Sys->FORKNS, nil);
	mkdirp("/tmp/veltro/.ns");
	caps := ref NsConstruct->Capabilities(
		"spawn" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restricttoolns(caps);
	if(err != nil) {
		result <-= sys->sprint("restricttoolns failed: %s", err);
		return;
	}
	ctl := sys->sprint("/prog/%d/ctl", parentpid);
	if(sys->stat(ctl).t0 < 0) {
		result <-= "the spawn tool's call does not see the owner's process";
		return;
	}
	if(sys->open(ctl, Sys->OWRITE) != nil) {
		result <-= "a confined process opened the owner's process's ctl for writing";
		return;
	}
	result <-= "";
}


# ============================================================================
# Process namespace allowlist
# Verifies a confined process can inspect itself but not its parent.
# ============================================================================
testProgAllowlist(t: ref T)
{
	result := chan of string;
	parentpid := sys->pctl(0, nil);
	spawn progAllowlistWorker(result, parentpid);
	r := <-result;
	if(r != "")
		t.error(r);
}

testExecProgAllowlist(t: ref T)
{
	result := chan of string;
	parentpid := sys->pctl(0, nil);
	spawn execProgAllowlistWorker(result, parentpid);
	r := <-result;
	if(r != "")
		t.error(r);
}

testExecShellProgAllowlist(t: ref T)
{
	result := chan of string;
	parentpid := sys->pctl(0, nil);
	spawn execShellProgAllowlistWorker(result, parentpid);
	r := <-result;
	if(r != "")
		t.error(r);
}

execShellProgAllowlistWorker(result: chan of string, parentpid: int)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"exec" :: nil, nil, "cat" :: nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (exec + shellcmds) failed: %s", err);
		return;
	}
	(parentok, nil) := sys->stat(sys->sprint("/prog/%d/ctl", parentpid));
	if(parentok >= 0) {
		result <-= "exec with shellcmds can control its parent process";
		return;
	}
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil) {
		result <-= "exec with shellcmds has no restricted process directory";
		return;
	}
	(n, nil) := sys->dirread(fd);
	if(n != 0) {
		result <-= "exec with shellcmds can enumerate other processes";
		return;
	}
	result <-= "";
}

execProgAllowlistWorker(result: chan of string, parentpid: int)
{
	sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"exec" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns (exec) failed: %s", err);
		return;
	}
	(parentok, nil) := sys->stat(sys->sprint("/prog/%d/ctl", parentpid));
	if(parentok >= 0) {
		result <-= "exec can control a sibling process";
		return;
	}
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil) {
		result <-= "exec restricted process directory is unavailable";
		return;
	}
	(n, nil) := sys->dirread(fd);
	if(n != 0) {
		result <-= "exec process directory is not empty";
		return;
	}
	result <-= "";
}

progAllowlistWorker(result: chan of string, parentpid: int)
{
	selfpid := sys->pctl(Sys->FORKNS, nil);
	caps := ref NsConstruct->Capabilities(
		"read" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil
	, nil, nil);
	err := nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= sys->sprint("restrictns failed: %s", err);
		return;
	}

	(selfok, nil) := sys->stat(sys->sprint("/prog/%d/status", selfpid));
	if(selfok < 0) {
		result <-= "current process should remain visible";
		return;
	}
	(parentok, nil) := sys->stat(sys->sprint("/prog/%d/ns", parentpid));
	if(parentok >= 0) {
		result <-= "parent process remains visible";
		return;
	}
	result <-= "";
}

# A confined process's name space holds its view and nothing under it
# (#1485): its mount table is empty beyond its root, so its ns lists no
# bind or mount, an unmount of any directory finds nothing to take off,
# and nothing the view left out is there after the attempts; above its
# root is its root.  An agent's, a tool call's with exec, and a
# subagent's, made inside a spawn call's.
Bagent, Bexec, Bchild: con iota;
builtwhats := array[] of {"an agent", "a tool call with exec", "a subagent"};

testBuiltNamespace(t: ref T)
{
	for(k := Bagent; k <= Bchild; k++) {
		result := chan of string;
		spawn builtWorker(k, result);
		r := <-result;
		if(r != "")
			t.error(builtwhats[k] + ": " + r);
	}
}

builtcaps(tools: list of string): ref NsConstruct->Capabilities
{
	return ref NsConstruct->Capabilities(tools, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil, nil, nil);
}

builtWorker(kind: int, result: chan of string)
{
	sys->pctl(Sys->FORKNS|Sys->FORKENV, nil);
	mkdirp("/tmp/veltro/.ns");
	# a variable the view leaves out
	if((hfd := sys->create("/env/HOME", Sys->OWRITE, 8r644)) != nil)
		sys->fprint(hfd, "/usr/inferno");
	hfd = nil;
	nsfd := sys->open(sys->sprint("/prog/%d/ns", sys->pctl(0, nil)), Sys->OREAD);
	err: string;
	case kind {
	Bagent =>
		err = nsconstruct->restrictns(builtcaps("read" :: nil));
	Bexec =>
		err = nsconstruct->restricttoolns(builtcaps("exec" :: nil));
	Bchild =>
		# the spawn call's worker, which makes its subagent's view
		# inside its own; its environment holds a session pointer
		if((sfd := sys->create("/env/VELTRO_SESSION", Sys->OWRITE, 8r644)) != nil)
			sys->fprint(sfd, "%s", BUILTSESSION);
		sfd = nil;
		err = nsconstruct->restricttoolns(builtcaps("spawn" :: nil));
		if(err == nil) {
			cr := chan of string;
			spawn builtChild(cr);
			r := <-cr;
			# what the subagent tried left the call's own as it was
			s := readfilecontent("/env/VELTRO_SESSION");
			if(r == "" && s != BUILTSESSION)
				r = sys->sprint("the spawn call's VELTRO_SESSION is %#q after its subagent's, not %#q", s, BUILTSESSION);
			result <-= r;
			return;
		}
	}
	if(err != nil)
		result <-= "restriction failed: " + err;
	else
		result <-= builtcheck(nsfd);
}

BUILTSESSION: con "built-session-1";

builtChild(result: chan of string)
{
	sys->pctl(Sys->FORKNS|Sys->NEWENV, nil);
	nsfd := sys->open(sys->sprint("/prog/%d/ns", sys->pctl(0, nil)), Sys->OREAD);
	if(nsfd == nil) {
		result <-= sys->sprint("cannot open its own ns: %r");
		return;
	}
	err := nsconstruct->restrictchildns(builtcaps("read" :: nil), 0);
	if(err != nil) {
		result <-= "restrictchildns failed: " + err;
		return;
	}
	if((r := builtcheck(nsfd)) != "") {
		result <-= r;
		return;
	}
	# a subagent's /env is empty: nothing of its spawn call's
	# environment, and nothing made or written there
	if(sys->stat("/env").t0 < 0) {
		result <-= "it has no /env";
		return;
	}
	if((names := lsnames("/env")) != nil) {
		result <-= "its /env holds " + hd names;
		return;
	}
	if(sys->open("/env/VELTRO_SESSION", Sys->OWRITE) != nil ||
	   sys->create("/env/VELTRO_SESSION", Sys->OWRITE, 8r666) != nil ||
	   sys->create("/env/builtprobe", Sys->OWRITE, 8r666) != nil) {
		result <-= "a write or a create in its /env was taken";
		return;
	}
	# its own environment device is its own, not the call's
	if(sys->bind("#e", "/env", Sys->MREPL) >= 0 &&
	   (fd := sys->create("/env/VELTRO_SESSION", Sys->OWRITE, 8r666)) != nil)
		sys->fprint(fd, "a subagent's");
	result <-= "";
}

# What a confined process finds of its name space: nil if nothing but
# its view
builtcheck(nsfd: ref Sys->FD): string
{
	if(nsfd == nil)
		return "its ns was not opened before the restriction";
	ns := "";
	buf := array[8192] of byte;
	while((n := sys->read(nsfd, buf, len buf)) > 0)
		ns += string buf[0:n];
	(nil, lines) := sys->tokenize(ns, "\n");
	cd := 0;
	for(l := lines; l != nil; l = tl l) {
		if(contains(hd l, "bind ") || contains(hd l, "mount "))
			return "its mount table holds " + hd l;
		if(len hd l > 3 && (hd l)[0:3] == "cd ")
			cd = 1;
	}
	if(!cd)
		return "its ns has no cd line: " + ns;
	root := lsnames("/");
	if(root == nil)
		return "its root lists nothing";
	if(sys->chdir("/") < 0 || !samenames(lsnames(".."), root) || !samenames(lsnames("/dis/.."), root))
		return "above its root is something else";
	for(round := 0; round < 3; round++)
		for(d := "/n" :: "/dis" :: "/dev" :: "/prog" :: "/env" :: "/lib" :: "/tmp" :: "/net" ::
			"/mnt" :: "/chan" :: "/" :: nil; d != nil; d = tl d)
			if(sys->unmount(nil, hd d) >= 0)
				return "an unmount of " + hd d + " took something off";
	for(p := "/net/tcp" :: "/usr" :: "/n/local" :: "/dis/wm" :: "/dev/sysctl" :: "/env/HOME" ::
		"/lib/ndb/local" :: "/tmp/.veltro-ns" :: nil; p != nil; p = tl p)
		if(sys->stat(hd p).t0 >= 0)
			return "after unmounting every directory " + hd p + " is there";
	if(!samenames(lsnames("/"), root))
		return "its root changed";
	return "";
}

# ============================================================================
# Main entry point
# ============================================================================
init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	nsconstruct = load NsConstruct NsConstruct->PATH;

	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}

	if(nsconstruct == nil) {
		sys->fprint(sys->fildes(2), "cannot load nsconstruct module: %r\n");
		raise "fail:cannot load nsconstruct";
	}

	testing->init();
	nsconstruct->init();

	# Check for verbose flag
	for(a := args; a != nil; a = tl a) {
		if(hd a == "-v")
			testing->verbose(1);
	}

	# Run tests
	run("RestrictDir", testRestrictDir);
	run("RestrictDirAsNone", testRestrictDirAsNone);
	run("ConfinedIsNone", testConfinedIsNone);
	run("ConfinedStandIn", testConfinedStandIn);
	run("ClosedTreeOpened", testClosedTreeOpened);
	run("RestrictDirExclusion", testRestrictDirExclusion);
	run("BindReplaceIdempotent", testBindReplaceIdempotent);
	run("RestrictNs", testRestrictNs);
	run("RestrictNsWsysPerActivity", testRestrictNsWsysPerActivity);
	run("TaskMetadataCapability", testTaskMetadataCapability);
	run("TmpVeltroIpcHidden", testTmpVeltroIpcHidden);
	run("TmpVeltroExplicitGrant", testTmpVeltroExplicitGrant);
	run("TmpVeltroTrustedIpcNotGrantable", testTmpVeltroTrustedIpcNotGrantable);
	run("ActivityScratchIsolation", testActivityScratchIsolation);
	run("NamespaceTraversalContainment", testNamespaceTraversalContainment);
	run("ExecTraversalContainment", testExecTraversalContainment);
	run("NetworkCapability", testNetworkCapability);
	run("EnvironmentAllowlist", testEnvironmentAllowlist);
	run("BaselineCapabilitySurface", testBaselineCapabilitySurface);
	run("ConcurrentShadowContainment", testConcurrentShadowContainment);
	run("ProgAllowlist", testProgAllowlist);
	run("ExecProgAllowlist", testExecProgAllowlist);
	run("ExecShellProgAllowlist", testExecShellProgAllowlist);
	run("RestrictNsShell", testRestrictNsShell);
	run("RestrictNsMnt", testRestrictNsMnt);
	run("RestrictNsMntLlm", testRestrictNsMntLlm);
	run("BuiltNamespace", testBuiltNamespace);
	run("RestrictNsGitToolDerived", testRestrictNsGitToolDerived);
	run("RestrictNsWalletGrant", testRestrictNsWalletGrant);
	run("RestrictNsSpeechGrant", testRestrictNsSpeechGrant);
	run("RestrictNsWikiaToolDerived", testRestrictNsWikiaToolDerived);
	run("RestrictNsMntCombined", testRestrictNsMntCombined);
	run("RestrictNsCalendarTool", testRestrictNsCalendarTool);
	run("RestrictNsMailTool", testRestrictNsMailTool);
	run("RestrictNsMcpDeny", testRestrictNsMcpDeny);
	run("RestrictNsRace", testRestrictNsRace);
	run("VerifyNs", testVerifyNs);
	run("AuditLog", testAuditLog);
	run("RestrictDirMissing", testRestrictDirMissing);
	run("TmpWritable", testTmpWritable);
	run("ExecGrantsShDis", testExecGrantsShDis);
	run("PathsExposure", testPathsExposure);
	run("NodevsBlocksDeviceAttach", testNodevsBlocksDeviceAttach);
	run("ToolCtlHidden", testToolCtlHidden);
	run("InvalidGrantPathsRejected", testInvalidGrantPathsRejected);
	run("InvalidCapabilityNamesRejected", testInvalidCapabilityNamesRejected);
	run("PrivilegedGrantPathsRejected", testPrivilegedGrantPathsRejected);
	run("SafeGrantPathsAccepted", testSafeGrantPathsAccepted);
	run("InvalidGrantTypeRejected", testInvalidGrantTypeRejected);
	run("StagedWriteOverlay", testStagedWriteOverlay);
	run("DirectWriteManifest", testDirectWriteManifest);

	# Print summary
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
