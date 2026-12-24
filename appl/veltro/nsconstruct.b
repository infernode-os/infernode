implement NsConstruct;

#
# nsconstruct.b - Namespace construction for Veltro agents (v3)
#
# SECURITY MODEL (v3): a view built, then a name space of it alone, as none
# ========================================================================
# Two halves.  The name space says what a confined process reaches;
# who it is says what it may do to that.
#
# restrictdir() is the view's primitive:
#   1. Create shadow directory
#   2. Bind allowed items from target into shadow
#   3. Bind shadow over target (MREPL)
# Result: target only shows allowed items. Everything else is invisible.
# This is an allowlist operation. No file copying, no sandbox directories,
# no cleanup needed. Capability attenuation is natural: children start
# from an already-restricted view and can only narrow further.
#
# A view so made is masked, not built: what it hides is still in the
# mount table beneath it, and an unmount shows it.  So the process is
# not left in it.  Once the view is made the process becomes none
# (cons(3)'s user file: one way), the view's root is exported by a
# process that is none, and the process takes a new name space (NEWNS)
# whose root is that export and whose mount table is empty: builtns().
#
# The owner's files are then what their permissions give anyone: read.
# What it may change is a mount, served by a process that is still the
# owner (cowfs for the scratch and a granted folder, an export for a
# tool's own state), and what it is lent to read where permissions say
# nothing (a path grant, /lib/veltro) is a mount too: a read-only export
# (export(2)).
# No bind here carries a flag that forbids writing: a server does.

include "sys.m";
	sys: Sys;

include "draw.m";

include "nsconstruct.m";

include "cowfs.m";
include "daytime.m";

include "bufio.m";
include "attrdb.m";
	attrdb: Attrdb;
	Db, Dbentry: import attrdb;

include "keyring.m";
	kr: Keyring;

include "audit.m";
	audit: Audit;

include "legacy.m";

# Trusted namespace construction state lives outside the agent workspace.
# /tmp is narrowed only after all shadow-backed binds have been installed.
SHADOW_BASE: con "/tmp/.veltro-ns/shadow";
AUDIT_DIR: con "/tmp/.veltro-ns/audit";

# Directory/file permissions.  The directories are walked and listed by
# the confined process, which is none: they hold mount points, and files
# only the owner writes.
DIR_MODE: con 8r755 | Sys->DMDIR;  # rwxr-xr-x directory
FILE_MODE: con 8r600;              # rw------- file

# Per-process shadow sequence counter.
# Combined with PID + millisec to avoid collisions between concurrent goroutines.
# Limbo has no atomic increment, but the ++ is on an int in a single goroutine
# context — callers that may race should coordinate externally.
shadowseq := 0;
# The shadows this instance made, by name, for shadows(): whoever
# reclaims a call's removes those and nothing else.
madeshadows: list of string;

# Thread-safe initialization
inited := 0;

init()
{
	if(inited)
		return;

	sys = load Sys Sys->PATH;
	inited = 1;
}

# Core primitive: restrict a directory to only allowed entries
# Creates a shadow dir with only the allowed items, then replaces target.
# With writable, names can be made in target and in the directories it
# shows (MCREATE); without, none can.  What may be done to an entry that
# is there is not said here: its owner's permissions or its server say.
restrictdir(target: string, allowed: list of string, writable: int): string
{
	if(sys == nil)
		init();

	(shadowdir, err) := freshshadow();
	if(err != nil)
		return err;

	for(a := allowed; a != nil; a = tl a) {
		item := hd a;
		# An entry is one name of the target.  Names come from callers
		# and, for a service's own listing, from its server: "..", or a
		# name with a slash, bound the target's parent (or anything)
		# into the view.
		if(!safename(item))
			return sys->sprint("cannot restrict %s: %s is not an entry name", target, item);
		# Avoid double-slash when target is "/"
		srcpath: string;
		if(target == "/")
			srcpath = "/" + item;
		else
			srcpath = target + "/" + item;
		dstpath := shadowdir + "/" + item;

		if(target == "/") {
			# Root restriction: skip stat to avoid deadlock on 9P
			# self-mounts like /tool. All root entries are dirs.
			# Bind failures are non-fatal (item may not exist).
			dfd := sys->create(dstpath, Sys->OREAD, DIR_MODE);
			if(dfd != nil)
				dfd = nil;
			rootflags := Sys->MREPL;
			if(writable)
				rootflags |= Sys->MCREATE;
			if(sys->bind(srcpath, dstpath, rootflags) < 0 && writable)
				sys->bind(srcpath, dstpath, Sys->MREPL);
		} else {
			# Check if source exists and get type
			(ok, dir) := sys->stat(srcpath);
			if(ok < 0)
				continue;  # Skip items that don't exist in target

			# Create mount point matching source type
			if(dir.mode & Sys->DMDIR) {
				dfd := sys->create(dstpath, Sys->OREAD, DIR_MODE);
				if(dfd != nil)
					dfd = nil;
			} else {
				dfd := sys->create(dstpath, Sys->OWRITE, FILE_MODE);
				if(dfd != nil)
					dfd = nil;
			}

			# Bind original into shadow.
			# When the outer target is writable, inner binds also need MCREATE
			# so that file creation inside subdirectories is permitted.
			# Without MCREATE on the inner bind, the kernel returns
			# "mounted directory forbids creation" for any create inside that subdir.
			# An entry that is a mount made without MCREATE (one an
			# earlier restriction emptied or cut down) cannot be bound
			# with it: it is shown as it is, and nothing is made in it.
			innerbindflags := Sys->MREPL;
			if(writable)
				innerbindflags |= Sys->MCREATE;
			if(sys->bind(srcpath, dstpath, innerbindflags) < 0 &&
			   (!writable || sys->bind(srcpath, dstpath, Sys->MREPL) < 0))
				return sys->sprint("cannot bind %s: %r", srcpath);
		}
	}

	bindflags := Sys->MREPL;
	if(writable)
		bindflags |= Sys->MCREATE;
	if(sys->bind(shadowdir, target, bindflags) < 0)
		return sys->sprint("cannot replace %s: %r", target);

	return nil;
}

# The lowest score a granted vision session keeps.  Its holder has no
# ctl to set one with, and the tool keeps what its caller asks for of
# what comes back; the server's own default (0.30) would be a floor.
Visfloor: con "0.05";

# What the vision tool is given of /mnt/vision: the models to read, and
# (session) one session's image, detections and status.  The session is
# made here, before its ctl goes out of view: nothing in the result can
# make another (clone), set a source (the session's ctl), write the
# server's ctl or name another session.  A session lasts while one of
# its files is open, so its status is left open in this process's file
# descriptors, by number: it ends with the call's worker, or the
# subagent, whose descriptors they are.  Made again from inside such a
# view (a subagent's, from its parent's call), the session is the one
# already there.
restrictvision(session: int): string
{
	V: con "/mnt/vision";
	allow := "models" :: nil;
	if(session) {
		id := "";
		cfd := sys->open(V + "/clone", Sys->OREAD);
		if(cfd != nil) {
			b := array[32] of byte;
			n := sys->read(cfd, b, len b);
			w: list of string;
			if(n > 0)
				(nil, w) = sys->tokenize(string b[0:n], " \n");
			if(w != nil)
				id = hd w;
		} else
			id = visionsession(V);
		if(isnumber(id)) {
			d := V + "/" + id;
			hold := sys->open(d + "/status", Sys->OREAD);
			if(hold != nil && sys->dup(hold.fd, -1) >= 0) {
				if(cfd != nil && (ctl := sys->open(d + "/ctl", Sys->OWRITE)) != nil)
					sys->fprint(ctl, "thresh %s", Visfloor);
				err := restrictdir(d, "image" :: "detections" :: "status" :: nil, 0);
				if(err != nil)
					return err;
				allow = id :: allow;
			}
		}
		cfd = nil;
	}
	return restrictdir(V, allow, 0);
}

# The descriptors, by number, that keep alive what this restricted name
# space was given: left open in the caller's table.  For whoever prunes
# its descriptors after its name space is made (a subagent does), which
# must keep these.  A vision session is all there is of the kind.
held(): list of int
{
	if(sys == nil)
		init();
	id := visionsession("/mnt/vision");
	if(id == "" || sys->stat("/mnt/vision/clone").t0 >= 0)
		return nil;
	fd := sys->open("/mnt/vision/" + id + "/status", Sys->OREAD);
	if(fd == nil)
		return nil;
	n := sys->dup(fd.fd, -1);
	if(n < 0)
		return nil;
	return n :: nil;
}

# the one session of a view that has no clone
visionsession(dir: string): string
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return "";
	id := "";
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(isnumber(d[i].name)) {
				if(id != "")
					return "";	# more than one: not such a view
				id = d[i].name;
			}
	}
	return id;
}

isnumber(s: string): int
{
	if(s == "" || len s > 9)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

# Who the name space is for.  The coordinator's (restrictns) is the
# agent loop's own.  A tool worker's (restricttoolns) is one call's, made
# by tools9p.  A child's (restrictchildns) is a spawned subagent's, made
# inside its parent's restricted name space from what the model asked for.
Kcoord, Ktool, Kchild: con iota;

# Apply full namespace restriction policy
restrictns(caps: ref Capabilities): string
{
	return restrictnsx(caps, Kcoord, 0);
}

# Tool workers must finish every shadow-backed restriction before the final
# /tmp replacement. Constructing another shadow afterward recreates
# /tmp/.veltro-ns inside the restricted writable view.
restricttoolns(caps: ref Capabilities): string
{
	return restrictnsx(caps, Ktool, 0);
}

# A spawned subagent's name space.  It is made from inside the parent's
# restricted name space, where the install's audit switch cannot be seen,
# so the caller says whether auditing is required (it has it from the
# tool server).  It differs from restrictns in what a child may not hold:
# its parent's tool server, and the model service.
restrictchildns(caps: ref Capabilities, auditrequired: int): string
{
	return restrictnsx(caps, Kchild, auditrequired);
}

# The refusals of restrictnsx for a child that need nothing done to find:
# the same checks, in the same order.
checkchildcaps(caps: ref Capabilities): string
{
	err := validatecapnames(caps.tools, "tool");
	if(err != nil)
		return err;
	err = validatetoolnames(caps.tools);
	if(err != nil)
		return err;
	err = validatecapnames(caps.shellcmds, "shell command");
	if(err != nil)
		return err;
	err = validatepaths(caps.paths, "path", caps.tools);
	if(err != nil)
		return err;
	err = validatepaths(caps.writepaths, "write path", caps.tools);
	if(err == nil)
		err = validatelive(caps);
	if(err != nil)
		return err;
	err = validatechildpaths(caps.paths);
	if(err != nil)
		return err;
	return validatechildtools(caps.tools);
}

# The current directory is a channel taken before the restriction: left
# so, a relative name was resolved outside it, from the directory the
# process started in (an agent asked for ../file read beside its grant,
# in the host's own tree).  It is taken again, by its name, in the
# restricted name space, or / if that name is not there.
#
# The process is none from here on, and so is all it spawns: the user
# file is opened while it is the owner's to write and written once the
# view is made.  A caller that is none already (a subagent's, made from
# inside its parent's name space) stays so.  Then it leaves the view's
# name space for one that holds the view alone (builtns).
#
# That a caller is none says it is confined only where none is not the
# host owner (ownernone).
restrictnsx(caps: ref Capabilities, kind: int, auditreq: int): string
{
	if(sys == nil)
		init();
	dot := "";
	dfd := sys->open(".", Sys->OREAD);
	if(dfd != nil)
		dot = sys->fd2path(dfd);
	dfd = nil;
	owner := whoami() != "none";
	err: string;
	if(!owner && (err = ownernone()) != nil)
		return err;
	ufd: ref Sys->FD;
	if(owner) {
		ufd = sys->open("/dev/user", Sys->OWRITE);
		if(ufd == nil)
			return sys->sprint("cannot become none: %r");
	}
	err = restrictnsx0(caps, kind, auditreq, owner);
	if(err != nil)
		return err;
	if(ufd != nil && sys->fprint(ufd, "none") < 0)
		return sys->sprint("cannot become none: %r");
	ufd = nil;
	return builtns(dot);
}

# The view was made by hiding: every mount of the name space it began
# from is still in its table, under a shadow, and an unmount (of /, of
# /n, of anything) shows what was there: the network to a call given
# none, the host's tree, a board's card.  The process is given one that
# holds the view and nothing under it.
#
# The view's root is exported, by a process that is none, so the
# export adds no right: what it reaches through each mount in the view
# is that mount's server's to say, as the user of its own attach.  Its
# environment is the process's own, which a device's files (/env) are
# read in.  A new name space (NEWNS) is made at the current directory,
# and a directory is entered before the mount point on it, never through
# it: so the export's root is a directory holding the view's root alone
# (restrictnsx0 made it, as the current directory, before /tmp hid it),
# and the process enters root there.  The new name space's root and
# dot are that channel and its mount table is empty: there is nothing
# to unmount.  What the process binds after is in its own table, over
# the view: Legacy->bind's pieces, a subagent's view, made inside this
# one.
#
# The name space the view was made in is left as it was, at dot, for
# any process that shares it, and is held by the export's copy alone
# once they go.
builtns(dot: string): string
{
	(fd, err) := startexport(".", 0, Sys->FORKNS);
	if(err != nil)
		return "build the name space: " + err;
	if(dot == "" || sys->chdir(dot) < 0)
		sys->chdir("/");
	if(sys->pctl(Sys->FORKNS, nil) < 0)
		return sys->sprint("build the name space: pctl FORKNS: %r");
	if(sys->mount(fd, nil, "/", Sys->MREPL, nil) < 0)
		return sys->sprint("build the name space: mount the view on /: %r");
	fd = nil;
	if(sys->chdir("/root") < 0)
		return sys->sprint("build the name space: enter the view: %r");
	if(sys->pctl(Sys->NEWNS, nil) < 0)
		return sys->sprint("build the name space: pctl NEWNS: %r");
	if(dot == "" || sys->chdir(dot) < 0)
		sys->chdir("/");
	return nil;
}

whoami(): string
{
	return readfile("/dev/user");
}

# The confinement is by identity: a confined process is none, and none
# is nobody, refused what is the host owner's.  Where the host owner's
# own name is none (emu takes the host account's name; /dev/hostowner
# can be written) a process that is none is the host owner: it was taken
# for one confined already, kept every permission the owner has (the
# owner's files, every Prog's ctl), and nothing said so.  There is no
# other name to give it, the user file being written once: the call is
# refused, saying why.  A restricted name space has no hostowner file
# (restrictdir of /dev), so a subagent's, made inside its parent's, is
# not asked again: its parent's was refused if the owner is none.
ownernone(): string
{
	if(readfile("/dev/hostowner") == "none")
		return "cannot confine: the host owner's name is none, which is the name a confined process is given, so a confined process would be the host owner; run InferNode as a user with another name";
	return nil;
}

# A tree lent to be read: a read-only export of src (export(2),
# Sys->EXPREADONLY) mounted at at.  The export answers as whoever made
# it, and refuses every change itself, whatever the files' owners or
# their file system would allow, and wherever in the tree a walk goes:
# mount points and unions beneath it are the export's side of the
# connection.
lend(src, at: string): string
{
	return exportat(src, at, Sys->EXPREADONLY, Sys->MREPL);
}

# A directory of the owner's that the confined process is to write is
# mounted from a server that is still the owner: an export of it, made
# before the process becomes none.  What is written lands in the
# directory, and nothing is kept beside its files.
give(dir: string): string
{
	return exportat(dir, dir, 0, Sys->MREPL|Sys->MCREATE);
}

exportat(src, at: string, expflag, mflag: int): string
{
	(fd, e) := startexport(src, expflag, Sys->FORKNS|Sys->NEWENV);
	if(e != nil)
		return e;
	if(sys->mount(fd, nil, at, mflag, nil) < 0)
		return sys->sprint("cannot export %s: mount %s: %r", src, at);
	return nil;
}

# The client's end of an export of src, to mount, made in the name
# space and environment groups pflag (for pctl) gives it.
startexport(src: string, expflag, pflag: int): (ref Sys->FD, string)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return (nil, sys->sprint("cannot export %s: pipe: %r", src));
	errc := chan of string;
	spawn exporter(src, p[0], expflag, pflag, errc);
	p[0] = nil;
	e := <-errc;
	if(e != nil)
		return (nil, sys->sprint("cannot export %s: %s", src, e));
	return (p[1], nil);
}

# An export holds the name space and the environment it was made in,
# for as long as it serves.  Made in the caller's it would hold the
# mount of itself, and neither would ever be freed: it is made in a copy
# of the name space, taken before the mount (FORKNS), with an
# environment of its own (NEWENV) unless it is to serve the caller's
# (builtns).  It ends when the other end of its pipe is closed.  That
# end is held by the mount: by every name space the mount is in (the
# caller's, and any copy taken after it), and by every file open
# through it or under a name that crosses a directory it serves (a
# channel keeps the mount points on its path).  When the last of them
# goes, the export reads end of file and lets its own copy go.
#
# So a server started here holds what was there when it started and
# nothing that changes after: a copy of the name space, and descriptors
# of its own (the kernel gives an export none of its starter's; the
# scratch's cowfs takes its own).  The servers of a name space then
# hold one another in the order they were made, and once its processes
# have gone they end, the last made first.  One that kept its starter's
# descriptors kept every file opened in them after: one under a
# directory a later export served held that export, whose copy of the
# name space held the first server's mount, and neither ended.
exporter(src: string, fd: ref Sys->FD, flag, pflag: int, errc: chan of string)
{
	e: string;
	if(sys->pctl(pflag, nil) < 0)
		e = sys->sprint("%r");
	else if(sys->export(fd, src, Sys->EXPASYNC|flag) < 0)
		e = sys->sprint("%r");
	fd = nil;
	errc <-= e;
}

# A granted path lent to be read.
lendpath(path: string): string
{
	return exportpath(path, Sys->EXPREADONLY, Sys->MREPL);
}

# A path as an export of it.  A directory is the export's root; a file
# is taken from an export of its directory, mounted where the finished
# name space has no name for it.
exportpath(path: string, expflag, mflag: int): string
{
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return nil;
	if(d.mode & Sys->DMDIR)
		return exportat(path, path, expflag, mflag);
	(parent, name) := splitlast(path);
	if(parent == "")
		parent = "/";
	(mnt, err) := freshshadow();
	if(err == nil)
		err = exportat(parent, mnt, expflag, mflag);
	if(err == nil && sys->bind(mnt + "/" + name, path, Sys->MREPL) < 0)
		err = sys->sprint("cannot export %s: %r", path);
	return err;
}

# A grant is a mount.  A service's tree that is one already (9P) is its
# server's to guard, whoever asks.  One that is not is a device's files
# or a file2chan server's, which the kernel checks against the caller's
# user (srv(3) keeps a server's files for its own user): none would be
# refused what the grant is for, so it is given through an export,
# which asks as the owner.
notmount(path: string): int
{
	(ok, d) := sys->stat(path);
	return ok >= 0 && d.dtype != 'M';
}

# True if path can be written, staged (overlaywritepaths) or as it is
# (livepaths), or lies in what can: placewrites sees to it.
writable(path: string, caps: ref Capabilities): int
{
	if(caps.actid < 0)
		return 0;
	return within(caps.writepaths, path) >= 0 || within(caps.livepaths, path) >= 0;
}

# The length of the narrowest of grants that covers path, or -1.
within(grants: list of string, path: string): int
{
	best := -1;
	for(; grants != nil; grants = tl grants)
		if(pathwithin(hd grants, path) && len hd grants > best)
			best = len hd grants;
	return best;
}

# A live grant: a directory that several agents, or agents and the user,
# work in at once (docs/AGENT-MEMORY.md).  Staged, what one writes no other
# sees.  It is given as a tool's own store is (give): written through an
# export that is still the owner, with nothing between.  Not of what every
# agent reads or keeps, nor of a service, whose files are its protocol.
livepath(path: string): string
{
	low := asciilower(path);
	for(l := "/dis" :: "/lib" :: "/dev" :: "/env" :: "/prog" :: "/fd" :: "/chan" ::
	    "/net" :: "/net.alt" :: "/tool" :: "/mnt" :: "/tmp/veltro" :: nil; l != nil; l = tl l)
		if(pathwithin(hd l, low) || pathwithin(low, hd l))
			return sys->sprint("%s cannot be live: %s is the system's", path, hd l);
	(ok, d) := sys->stat(path);
	if(ok >= 0 && (d.mode & Sys->DMDIR) == 0)
		return sys->sprint("%s cannot be live: not a directory", path);
	return nil;
}

validatelive(caps: ref Capabilities): string
{
	err := validatepaths(caps.livepaths, "live path", caps.tools);
	for(l := caps.livepaths; l != nil && err == nil; l = tl l)
		err = livepath(hd l);
	return err;
}

servelive(caps: ref Capabilities): (list of (string, ref Sys->FD), string)
{
	lives: list of (string, ref Sys->FD);
	if(caps.actid < 0)
		return (nil, nil);
	for(l := caps.livepaths; l != nil; l = tl l) {
		if(sys->stat(hd l).t0 < 0)
			continue;
		(fd, err) := startexport(hd l, 0, Sys->FORKNS|Sys->NEWENV);
		if(err != nil)
			return (nil, err);
		lives = (hd l, fd) :: lives;
	}
	return (lives, nil);
}

# The writable grants put in their places.  With a live one among them,
# the widest first, so that of a grant inside another the narrower is what
# is met there; and what is granted to be read inside a live directory is
# lent after it (inside a staged one a write harms nothing).
placewrites(caps: ref Capabilities, lives: list of (string, ref Sys->FD)): string
{
	if(lives == nil)
		return overlaywritepaths(caps.writepaths, caps.actid);
	reads: list of string;
	for(p := caps.paths; p != nil; p = tl p)
		if(!inlist(hd p, caps.writepaths) && !inlist(hd p, caps.livepaths) &&
		   within(caps.livepaths, hd p) > within(caps.writepaths, hd p))
			reads = hd p :: reads;
	last := 0;
	for(;;) {
		# the next length there is
		n := 0;
		for(l := lives; l != nil; l = tl l)
			n = nextlen(n, last, (hd l).t0);
		for(p = caps.writepaths; p != nil; p = tl p)
			n = nextlen(n, last, hd p);
		for(p = reads; p != nil; p = tl p)
			n = nextlen(n, last, hd p);
		if(n == 0)
			return nil;
		last = n;
		for(l = lives; l != nil; l = tl l) {
			(path, fd) := hd l;
			if(len path == n && sys->mount(fd, nil, path, Sys->MREPL|Sys->MCREATE, nil) < 0)
				return sys->sprint("live %s: mount: %r", path);
		}
		for(p = caps.writepaths; p != nil; p = tl p)
			if(len hd p == n && !inlist(hd p, caps.livepaths)) {
				err := overlaywritepaths(hd p :: nil, caps.actid);
				if(err != nil)
					return err;
			}
		for(p = reads; p != nil; p = tl p)
			if(len hd p == n) {
				err := lendpath(hd p);
				if(err != nil)
					return err;
			}
	}
}

nextlen(n, last: int, path: string): int
{
	if(len path > last && (n == 0 || len path < n))
		return len path;
	return n;
}

# The perm of a path grant as the manifest shows it.
grantperm(path: string, caps: ref Capabilities): string
{
	if(!writable(path, caps))
		return "ro";
	if(inlist(path, caps.livepaths))
		return "live";
	if(!inlist(path, caps.writepaths) && within(caps.livepaths, path) > within(caps.writepaths, path))
		return "ro";
	return "cow";
}

# The path grants outside the system's trees (/n/local, and the roots
# a grant adds), each lent to be read unless it is to be written.
lendgrants(caps: ref Capabilities, roots: list of string): string
{
	for(p := caps.paths; p != nil; p = tl p) {
		path := hd p;
		if(!prefix(path, "/n/local/")) {
			(first, nil) := splitfirst(path[1:]);
			if(!inlist(first, roots))
				continue;
		}
		if(writable(path, caps))
			continue;
		err := lendpath(path);
		if(err != nil)
			return err;
	}
	return nil;
}

# A new directory under SHADOW_BASE, for a view's entries or a mount
# point.  It must be new: one that was already there was taken as it
# stood, with whatever an earlier call (or anyone who can write /tmp)
# had left in it, and became part of this view.  (Names repeat: a later
# emulator has the same pids at the same times, and /tmp outlives it.
# The next free one is taken.)
freshshadow(): (string, string)
{
	err := mkdirp(SHADOW_BASE);
	if(err != nil)
		return (nil, err);
	pid := sys->pctl(0, nil);
	for(try := 0; try < 100000; try++) {
		name := sys->sprint("%s/%d-%d-%d", SHADOW_BASE, pid, shadowseq++, sys->millisec());
		if(sys->stat(name).t0 >= 0)
			continue;
		if(sys->create(name, Sys->OREAD, DIR_MODE) != nil) {
			madeshadows = name :: madeshadows;
			return (name, nil);
		}
		if(sys->stat(name).t0 < 0)
			break;	# not a name taken meanwhile: it cannot be made
	}
	return (nil, sys->sprint("cannot create a shadow directory in %s: %r", SHADOW_BASE));
}

# The directories a confined process walks were the owner's alone
# (0700) while it ran as the owner.  One left so by that version is
# opened; if it cannot be, the restriction says which to remove.
opendir(path: string): string
{
	mkdirp(path);
	(ok, d) := sys->stat(path);
	if(ok < 0 || (d.mode & 8r055) == 8r055)
		return nil;
	nd := sys->nulldir;
	nd.mode = d.mode | 8r055;
	if(sys->wstat(path, nd) < 0)
		return sys->sprint("%s is closed to an agent's user and cannot be opened (%r): remove it", path);
	return nil;
}

restrictnsx0(caps: ref Capabilities, kind: int, auditreq: int, owner: int): string
{
	hidemetadata := kind != Kcoord;
	# The spawn tool's own worker: the parent of the subagents it starts.
	spawnworker := kind == Ktool && inlist("spawn", caps.tools);

	# Preserve only the append capability while constructing the namespace.
	# /mnt is restricted below, so opening Audit->LOGFILE afterward cannot work;
	# keeping the FD local also avoids exposing the audit tree to the tool worker.
	# The switch is a file of the install's, which a child, made inside a
	# restricted name space, cannot see: there it is the caller's word.
	# (A child asked the file, did not find it, and ran unrecorded.)
	(auditon, nil) := sys->stat(Audit->ONFILE);
	auditrequired := auditon >= 0 || auditreq;
	auditfd := sys->open(Audit->LOGFILE, Sys->OWRITE);
	if(auditrequired && auditfd == nil)
		return "required audit sink unavailable";

	err := validatecapnames(caps.tools, "tool");
	if(err != nil)
		return err;
	err = validatetoolnames(caps.tools);
	if(err != nil)
		return err;
	err = validatecapnames(caps.shellcmds, "shell command");
	if(err != nil)
		return err;
	err = validatepaths(caps.paths, "path", caps.tools);
	if(err != nil)
		return err;
	err = validatepaths(caps.writepaths, "write path", caps.tools);
	if(err == nil)
		err = validatelive(caps);
	if(err != nil)
		return err;
	if(kind == Kchild) {
		err = validatechildpaths(caps.paths);
		if(err != nil)
			return err;
		err = validatechildtools(caps.tools);
		if(err != nil)
			return err;
	}
	# What a child's /tool says of it, read while the parent's is there.
	childactivity := "";
	if(kind == Kchild) {
		childactivity = readfile("/tool/activity");
		while(len childactivity > 0 && childactivity[len childactivity - 1] == '\n')
			childactivity = childactivity[0:len childactivity - 1];
	}
	# Whose state this name space keeps: the store key its tool server
	# gives /tool (an activity's, or a session's of it), read before /tool
	# is narrowed.  A child's is its parent's.
	storekey := toolstorekey();
	if(storekey == nil && caps.actid >= 0)
		storekey = string caps.actid;
	if(storekey == nil && kind == Kchild && alldigits(childactivity))
		storekey = string int childactivity;

	# What is given live is served as it is before any of it is narrowed,
	# and mounted last (placewrites): the view's binds take no create, and
	# a grant above it may be lent or staged.
	lives: list of (string, ref Sys->FD);
	(lives, err) = servelive(caps);
	if(err != nil)
		return err;

	# Set up infrastructure directories first (before any restrictdir calls).
	# These must exist because: (1) restrictdir creates shadow dirs under
	# SHADOW_BASE, and (2) after bind-replace on /tmp, the MREPL mount
	# lacks MCREATE — new subdirectories cannot be created at the mount point.
	# Pre-creating them here ensures they exist as real subdirectories.
	# A caller that is none (a subagent's) has them from its parent, or
	# does without.
	infra := array[] of {
		"/tmp/veltro",
		"/tmp/veltro/.ns",
		"/tmp/veltro/scratch",
		"/tmp/veltro/memory",
		"/tmp/veltro/cow",
		"/tmp/veltro/plans",
		"/tmp/veltro/todo",
		"/tmp/veltro/tasks",
		"/tmp/.veltro-ns",
		SHADOW_BASE,
		AUDIT_DIR,
	};
	for(ii := 0; ii < len infra; ii++) {
		if(!owner)
			mkdirp(infra[ii]);
		else if((derr := opendir(infra[ii])) != nil)
			return derr;
	}

	# 1. Restrict /dis to: lib/, veltro/ (plus shell+cmd if exec tool is loaded,
	#    plus any /dis/ subdirectories granted via caps.paths e.g. "/dis/wm")
	disallow := "lib" :: "veltro" :: nil;
	if(inlist("exec", caps.tools) || caps.shellcmds != nil) {
		# exec tool needs sh.dis (shell interpreter) to run commands
		disallow = "sh.dis" :: disallow;
		for(c := caps.shellcmds; c != nil; c = tl c)
			disallow = (hd c) + ".dis" :: disallow;
	}
	# Expose /dis/ subdirectories listed in caps.paths (e.g. "/dis/wm" → "wm"),
	# but not the legacy pieces: those go with the network, below, and a
	# path grant of them gives nothing.  In any case of the name: on a
	# host whose file names fold case /dis/Legacy is the same directory.
	for(dp := filterpaths(caps.paths, "/dis/"); dp != nil; dp = tl dp) {
		(first, nil) := splitfirst(hd dp);
		if(first != "" && asciilower(first) != "legacy" && !inlist(first, disallow))
			disallow = first :: disallow;
	}
	# The legacy cryptographic pieces (legacy(2)) are a tree beside lib,
	# so a confined name space does not hold them and speaks the core.
	# A tool given the network is given them with it: it dials peers
	# that have not moved, and binds them itself (Legacy->bind).
	legacypieces := needsnet(caps.tools) && sys->stat(Legacy->TREE).t0 >= 0;
	if(legacypieces)
		disallow = "legacy" :: disallow;
	err = restrictdir("/dis", disallow, 0);
	if(err != nil)
		return sys->sprint("restrict /dis: %s", err);

	# 2. If tools specified, restrict /dis/veltro/tools/ to granted tools only
	if(caps.tools != nil) {
		toolallow: list of string;
		for(t := caps.tools; t != nil; t = tl t)
			toolallow = (hd t) + ".dis" :: toolallow;
		err = restrictdir("/dis/veltro/tools", toolallow, 0);
		if(err != nil)
			return sys->sprint("restrict /dis/veltro/tools: %s", err);
	}

	# What is left of /dis is lent: a read-only export of it as this
	# name space has it.  Its files are the owner's, and none is not;
	# but whether a file store holds none to that is the store's own
	# affair (a Windows host's does not; nor does a FAT card, nor a
	# memory file system), so the tree comes from a server that refuses
	# every change, as everything else lent to be read does.
	if(owner) {
		err = lend("/dis", "/dis");
		if(err != nil)
			return sys->sprint("lend /dis: %s", err);
	}

	# 3. Restrict /dev to: cons, null, time, user
	# time is the clock; required by daytime->now() for TLS cert validation.
	# user says who the process is (none).  Neither is this process's
	# to write: cons(3) keeps both for the owner.
	err = restrictdir("/dev", "cons" :: "null" :: "time" :: "user" :: nil, 0);
	if(err != nil)
		return sys->sprint("restrict /dev: %s", err);

	# 4-5. Restrict /n to explicitly granted entries only.
	# /n is the IMPORT YARD — foreign trees imported intact (docs/NAMESPACE-LAYOUT.md).
	# All /n/ entries are capability-driven — never auto-exposed by existence:
	#   /n/pres-* — caps.xenith != 0
	#   /n/local  — /n/local/ subpaths in caps.paths
	# NB: speech9p moved to /mnt/speech (INFR-403); it is a fixed-function
	# grant of the say and hear tools, narrowed in step 5b.
	# NB: wallet9p moved to /mnt/wallet (INFR-400); its filtered view is built
	# in step 5b.
	# NB: the LLM (llm9p) and the UI presentation surface (luciuisrv) are no longer
	# /n entries — their schemas are ours, so they live at /mnt/llm and /mnt/ui
	# (docs/NAMESPACE-LAYOUT.md, INFR-254). Both are handled by the uniform /mnt
	# machinery (step 5b). /n no longer special-cases the agent's services — it
	# collapses to genuine foreign imports.
	services: list of string;	# granted trees that are not mounts
	(nok, nil) := sys->stat("/n");
	if(nok >= 0) {
		nallow: list of string;

		# MCP providers (mc9p, mcp9p adapters) and the LLM (llm9p) mount under
		# /mnt — they synthesize their own schema (docs/NAMESPACE-LAYOUT.md). All
		# /mnt grants are handled in step 5b below, not here.

		# (The UI presentation surface moved to /mnt/ui — granted + sub-restricted
		# by the uniform /mnt machinery in step 5b, like /mnt/llm and /mnt/mcp.
		# It is no longer a /n entry. INFR-254.)

		# /n/pres-* — only if Xenith (GUI) access is granted
		if(caps.xenith) {
			(presok, nil) := sys->stat("/n/pres-clone");
			if(presok >= 0) {
				nallow = "pres-launch" :: nallow;
				nallow = "pres-keyboard" :: nallow;
				nallow = "pres-pointer" :: nallow;
				nallow = "pres-winname" :: nallow;
				nallow = "pres-clone" :: nallow;
			}
		}

		# /n/dashboard — the task board (taskboard9p), where the task
		# tool posts a new task's label.  Fixed-function: only that tool.
		if(inlist("task", caps.tools)) {
			(dashok, nil) := sys->stat("/n/dashboard");
			if(dashok >= 0)
				nallow = "dashboard" :: nallow;
		}

		# /n/local — only if /n/local/ subpaths granted via caps.paths
		localpaths := filterpaths(caps.paths, "/n/local/");
		if(localpaths != nil)
			nallow = "local" :: nallow;

		for(ns := nallow; ns != nil; ns = tl ns)
			if(hd ns != "local" && notmount("/n/" + hd ns))
				services = "/n/" + hd ns :: services;
		err = restrictdir("/n", nallow, 0);
		if(err != nil)
			return sys->sprint("restrict /n: %s", err);

		# Drill down /n/local to only the granted paths
		if(localpaths != nil) {
			lerr := restrictlocal(localpaths);
			if(lerr != nil)
				return sys->sprint("restrict /n/local: %s", lerr);
		}
	}

	# 5b. Restrict /mnt to explicitly granted application mount points.
	keepmnt := 0;
	# /mnt holds trees WE synthesize (the schema is ours) — MCP adapters at
	# /mnt/mcp/<server>, webfs, etc. (docs/NAMESPACE-LAYOUT.md). Like /n, every
	# entry is capability-driven, never auto-exposed by existence. restrictpath
	# drills as deep as the caps specify, so a "/mnt/mcp/osm" grant exposes ONLY
	# that subtree (least privilege for the sub-agent MCP bridge, INFR-247);
	# caps.mcproviders (generic mc9p) grants the whole /mnt/mcp, whatever its
	# entries say (their domains and netgrant are not read). "mnt" is added
	# to the root safe-list (step 8) only when something here is granted —
	# otherwise a confined agent sees no /mnt at all.
	# Every /mnt mount is capability-driven (least privilege): a child sees a
	# /mnt subtree ONLY when its capabilities name it. Nothing is granted merely
	# because the directory exists — otherwise a confined child would see /mnt
	# (and the model service under it) regardless of what it was granted.
	#
	# /mnt/llm is NOT granted here by existence. An agent that drives its own LLM
	# session opens it BY PATH after restriction, so it lists "/mnt/llm" in
	# caps.paths (repl does this for its loop) and it is picked up by filterpaths
	# above. A spawned sub-agent instead inherits a pre-opened session FD from its
	# parent (subagent.b llmaskfd) — an open FD survives namespace restriction —
	# so it needs no /mnt/llm mount and must not be handed the whole service tree.
	#
	# /mnt/msg (msg9p) is likewise caps-driven: a message task agent reads
	# /mnt/msg/status by path, so it is granted "/mnt/msg" explicitly via
	# caps.paths (the message policy adds paths=/mnt/msg).
	# SECURITY INVARIANT: changes here must keep the negative, positive, and
	# composition cases in tests/veltro_security_test.b in sync.
	mntpaths := filterpaths(caps.paths, "/mnt/");
	# Message descendants are separate proposal capabilities but /mnt/msg has
	# its own protocol-aware filter below. Recursing through them here and then
	# filtering the service a second time creates inconsistent stacked mounts.
	# The wallet is one capability: "/mnt/wallet" grants the filtered view
	# restrictwallet() builds below, and nothing beneath it is a grant of its
	# own, so a path under it is dropped rather than drilled (INFR-400).
	mnttop: list of string;
	for(mp0 := mntpaths; mp0 != nil; mp0 = tl mp0) {
		if(prefix(hd mp0, "wallet/"))
			continue;
		if(prefix(hd mp0, "msg/")) {
			if(!inlist("msg", mnttop))
				mnttop = "msg" :: mnttop;
		} else
			mnttop = hd mp0 :: mnttop;
	}
	mntpaths = mnttop;
	if(caps.mcproviders != nil && !inlist("mcp", mntpaths))
		mntpaths = "mcp" :: mntpaths;	# whole /mnt/mcp for generic mc9p
	# Matrix is a fixed-function capability. Derive its control filesystem from
	# the tool name so generic filesystem and shell tools cannot request it.
	if(inlist("matrix", caps.tools)) {
		(matrixok, nil) := sys->stat("/mnt/matrix");
		if(matrixok >= 0 && !inlist("matrix", mntpaths))
			mntpaths = "matrix" :: mntpaths;
	}
	# /mnt/wsys — the window manager's window pictures (wmsrv(2) wsys), one
	# tree per Lucifer activity at /mnt/wsys/<actid>.  Fixed-function: only
	# the window tool, and only its own activity's tree, which is bound over
	# /mnt/wsys itself so no other activity is even nameable.
	if(inlist("window", caps.tools) && caps.actid >= 0) {
		own := "/mnt/wsys/" + string caps.actid;
		(wok, nil) := sys->stat(own);
		if(wok >= 0 && sys->bind(own, "/mnt/wsys", Sys->MREPL) >= 0 &&
		   !inlist("wsys", mntpaths))
			mntpaths = "wsys" :: mntpaths;
	}
	# /mnt/mail — the mail tool's, and only mail9p's read-only view
	# (mail9p -r, /mnt/mailro) bound over it: reading, searching and
	# marking mail, never compose, draft-reply or the root's ctl.  With no
	# view mounted the tool gets nothing: the full tree is never given.
	if(inlist("mail", caps.tools)) {
		(mrok, nil) := sys->stat("/mnt/mailro");
		if(mrok >= 0 && sys->bind("/mnt/mailro", "/mnt/mail", Sys->MREPL) >= 0 &&
		   !inlist("mail", mntpaths))
			mntpaths = "mail" :: mntpaths;
	}
	# /mnt/vision — recognition (visionfs(4)). Fixed-function service
	# authority: the vision tool receives it per-invocation; generic path
	# grants cannot. It is a picture's words, not a camera's frames:
	# /mnt/video is never granted with it. Narrowed below to the models
	# and one session's picture and answer: the whole mount was given,
	# as the server's user, so the tool's holder could also load and
	# unload models (ctl), have the server open any feed, a camera
	# among them (a session's src), and read every other session.
	vismnt := 0;
	if(inlist("vision", caps.tools)) {
		(visok, nil) := sys->stat("/mnt/vision");
		if(visok >= 0 && !inlist("vision", mntpaths)) {
			mntpaths = "vision" :: mntpaths;
			vismnt = 1;
		}
	}
	# /mnt/gps — the GPS receiver (gpsfs(4)). Fixed-function: only the gps
	# tool, and only its read files (narrowed below), never ctl or feed, so
	# an agent can learn where it is but cannot choose the receiver or put a
	# position in. Generic path grants cannot reach it.
	gpsmnt := 0;
	if(inlist("gps", caps.tools)) {
		(gpsok, nil) := sys->stat("/mnt/gps");
		if(gpsok >= 0 && !inlist("gps", mntpaths)) {
			mntpaths = "gps" :: mntpaths;
			gpsmnt = 1;
		}
	}
	# /mnt/speech — speech(4). Fixed-function: the say tool gets say and
	# voices, the hear tool ask, which waits for the user to choose to speak
	# and never opens the microphone itself. Never listen (everything the
	# user says, to anything), talk (the microphone's switch) or ctl (the
	# engine: point it elsewhere and the microphone goes there). Generic
	# path grants cannot reach it.
	speechallow: list of string;
	if(inlist("say", caps.tools))
		speechallow = "say" :: "voices" :: speechallow;
	if(inlist("hear", caps.tools))
		speechallow = "ask" :: speechallow;
	if(speechallow != nil) {
		(spok, nil) := sys->stat("/mnt/speech");
		if(spok >= 0 && !inlist("speech", mntpaths))
			mntpaths = "speech" :: mntpaths;
		else if(spok < 0)
			speechallow = nil;
	}
	# /mnt/git — fixed-function git service (git/fs, mounted by the git tool
	# during trusted init; migrated from /n/git per docs/NAMESPACE-LAYOUT.md,
	# INFR-401). Derived only from the git tool; generic path grants cannot
	# expose gitfs ctl/raw repository state to unrelated tools.
	if(inlist("git", caps.tools)) {
		(gitok, nil) := sys->stat("/mnt/git");
		if(gitok >= 0 && !inlist("git", mntpaths))
			mntpaths = "git" :: mntpaths;
	}
	# /mnt/wikia — fixed-function wiki agent service (wiki9p; migrated from
	# /n/wikia per docs/NAMESPACE-LAYOUT.md, INFR-402). The wiki tool receives
	# it per-invocation; generic path grants cannot drive ctl/query directly.
	if(inlist("wiki", caps.tools)) {
		(wikiaok, nil) := sys->stat("/mnt/wikia");
		if(wikiaok >= 0 && !inlist("wikia", mntpaths))
			mntpaths = "wikia" :: mntpaths;
	}
	# Calendar is a fixed-function read capability. Derive /mnt/cal from the
	# tool name so generic filesystem and shell tools cannot request it; the
	# subtree is narrowed below to the read-only query files.
	if(inlist("calendar", caps.tools)) {
		(calok, nil) := sys->stat("/mnt/cal");
		if(calok >= 0 && !inlist("cal", mntpaths))
			mntpaths = "cal" :: mntpaths;
	}
	# /mnt/ui — presentation surface (luciuisrv), granted only to fixed-function
	# UI tools. Per-invocation caps prevent unrelated tools from inheriting it.
	# Capability-gated exactly as before, now under /mnt. The grant exposes the
	# whole /mnt/ui; the subtree is then narrowed below (activity/ always; ctl if
	# the task tool is granted), preserving the old /mnt/ui least-privilege.
	# A spawned child has one name space for all its tools.  One that can
	# run commands (exec, shell) beside a UI tool would hold the UI's
	# files for those commands to write, an activity's conversation
	# input among them: it gets none, and its UI tool says so.  (A
	# tools9p call is one tool's, so exec's never had them.)
	uimnt := 0;
	runscode := inlist("exec", caps.tools) || inlist("shell", caps.tools) || caps.shellcmds != nil;
	if(needsui(caps.tools) && !(kind == Kchild && runscode)) {
		(uimntok, nil) := sys->stat("/mnt/ui");
		if(uimntok >= 0 && !inlist("ui", mntpaths)) {
			mntpaths = "ui" :: mntpaths;
			uimnt = 1;
		}
	}
	# /mnt/factotum — the credential agent. A fixed-function tool can receive it
	# only when the same agent cannot execute arbitrary code. Otherwise exec or
	# shell could query unrelated credentials stored in the shared factotum.
	# Mixed grants fail closed: websearch reports its key unavailable. A future
	# per-credential broker may safely remove this incompatibility (INFR-363).
	if((inlist("git", caps.tools) || inlist("websearch", caps.tools)) &&
	   !inlist("exec", caps.tools) && !inlist("shell", caps.tools)) {
		(facok, nil) := sys->stat("/mnt/factotum");
		if(facok >= 0 && !inlist("factotum", mntpaths))
			mntpaths = "factotum" :: mntpaths;
	}
	# /mnt/wallet (wallet9p) only if it is mounted, as the old /n/wallet was.
	if(inlist("wallet", mntpaths)) {
		(walletok, nil) := sys->stat("/mnt/wallet");
		if(walletok < 0)
			mntpaths = dropname("wallet", mntpaths);
	}
	if(mntpaths != nil) {
		(mntok, nil) := sys->stat("/mnt");
		if(mntok >= 0) {
			for(ms := mntpaths; ms != nil; ms = tl ms) {
				(mfirst, nil) := splitfirst(hd ms);
				if(!inlist("/mnt/" + mfirst, services) && notmount("/mnt/" + mfirst))
					services = "/mnt/" + mfirst :: services;
			}
			err = restrictpath("/mnt", mntpaths);
			if(err != nil)
				return sys->sprint("restrict /mnt: %s", err);
			keepmnt = 1;
			# /mnt/ui sub-restriction: activity/ always; ctl only if task granted.
			if(uimnt) {
				uiallow := "activity" :: nil;
				if(inlist("task", caps.tools))
					uiallow = "ctl" :: uiallow;
				uerr := restrictdir("/mnt/ui", uiallow, 0);
				if(uerr == nil && !inlist("task", caps.tools))
					uerr = ownactivity(caps.actid, kind);
				if(uerr != nil)
					return sys->sprint("restrict /mnt/ui: %s", uerr);
			}
			# /mnt/speech sub-restriction: the tools' files only.
			if(speechallow != nil) {
				serr := restrictdir("/mnt/speech", speechallow, 0);
				if(serr != nil)
					return sys->sprint("restrict /mnt/speech: %s", serr);
			}
			# /mnt/vision sub-restriction: the models, and for whoever
			# runs the tool (a call's worker, a subagent) a session.
			if(vismnt) {
				verr := restrictvision(kind != Kcoord);
				if(verr != nil)
					return sys->sprint("restrict /mnt/vision: %s", verr);
			}
			# /mnt/gps sub-restriction: the read files only.
			if(gpsmnt) {
				gerr := restrictdir("/mnt/gps",
					"position" :: "fix" :: "event" :: "satellites" :: "traffic" :: "time" :: "status" :: nil, 0);
				if(gerr != nil)
					return sys->sprint("restrict /mnt/gps: %s", gerr);
			}
			# /mnt/msg sub-restriction: granting "/mnt/msg" exposes only the READ
			# surface (status — the inbox). The proposal endpoint (draft), trusted
			# control file (ctl), and flag endpoint are NEVER exposed by the bare
			# grant; they are separate capabilities named explicitly in caps.paths.
			# A draft is inert until trusted code consumes it through approve.
			if(inlist("msg", mntpaths)) {
				msgallow := "status" :: nil;
				msgwrite := 0;
				if(inlist("/mnt/msg/draft", caps.paths)) {
					msgallow = "draft" :: msgallow;
					msgwrite = 1;	# proposal endpoint must be writable
				}
				if(inlist("/mnt/msg/flag", caps.paths)) {
					msgallow = "flag" :: msgallow;
					msgwrite = 1;
				}
				merr: string;
				if(msgwrite)
					merr = restrictdir("/mnt/msg", msgallow, 1);
				else
					merr = restrictdir("/mnt/msg", msgallow, 0);
				if(merr != nil)
					return sys->sprint("restrict /mnt/msg: %s", merr);
			}
			# /mnt/wallet sub-restriction: accounts, default and network, and
			# in each account only its proposal and read files.
			if(inlist("wallet", mntpaths)) {
				werr := restrictwallet();
				if(werr != nil)
					return sys->sprint("restrict /mnt/wallet: %s", werr);
			}
			# /mnt/cal sub-restriction: the calendar tool (the only way to
			# /mnt/cal; a path grant of it is refused) exposes only the read-only aggregated query
			# files and draft, where it proposes an event. Account
			# management and event creation (ctl), the proposals and
			# their verdicts (pending, approve, deny) and the reminder
			# stream (alerts — msg9p's feed, not the agent's) stay with
			# the trusted controller.
			if(inlist("cal", mntpaths)) {
				cerr := restrictdir("/mnt/cal", "today" :: "upcoming" :: "draft" :: nil, 0);
				if(cerr != nil)
					return sys->sprint("restrict /mnt/cal: %s", cerr);
			}
		}
	}

	# Defense-in-depth: drop caller-named MCP tool basenames from every granted
	# /mnt/mcp/<server>/tools listing, so the tool dir (and its /call path) is
	# invisible to the child's mcpdiscover regardless of which servers were
	# granted. The names are caller policy; nsconstruct never interprets them.
	if(caps.mcpdeny != nil) {
		derr := denymcptools(caps.mcpdeny);
		if(derr != nil)
			return sys->sprint("deny mcp tools: %s", derr);
	}

	# 6. Restrict /lib to: veltro/, certs/, plus any /lib/ subdirectories
	# granted via caps.paths (a tool's data, as its manifest's paths=
	# names: /lib/<tool>), the owner's files as the rest of /lib is.
	# certs/ is the TLS root CA store; required by x509->verify_certchain().
	(libok, nil) := sys->stat("/lib");
	if(libok >= 0) {
		liballow := "veltro" :: "certs" :: nil;
		for(lp := filterpaths(caps.paths, "/lib/"); lp != nil; lp = tl lp) {
			(first, nil) := splitfirst(hd lp);
			if(first == "" || inlist(first, liballow) || ambientauthoritypath("/lib/" + first))
				continue;
			(lok, nil) := sys->stat("/lib/" + first);
			if(lok < 0)
				continue;
			liballow = first :: liballow;
		}
		err = restrictdir("/lib", liballow, 0);
		if(err != nil)
			return sys->sprint("restrict /lib: %s", err);
		# Legacy setup instructions stored API keys here. Keep the application
		# tree but replace its credential directory with an empty namespace.
		(keyok, nil) := sys->stat("/lib/veltro/keys");
		if(keyok >= 0) {
			err = restrictdir("/lib/veltro/keys", nil, 0);
			if(err != nil)
				return sys->sprint("restrict /lib/veltro/keys: %s", err);
		}
		# /lib is lent, as /dis is.  It holds a union besides: the
		# user's own directories are bound before the system's at
		# /lib/veltro (the login profile's bind -bc of lib/veltro, and
		# of its agents), with the prompts and agent definitions every
		# later agent is given.  The export serves the tree as this
		# name space has it, those members included.
		if(owner) {
			err = lend("/lib", "/lib");
			if(err != nil)
				return sys->sprint("lend /lib: %s", err);
		}
	}

	# 7. Restrict /env to the one application-owned session pointer. Environment
	# groups are commonly inherited from the launching shell and may contain
	# credentials. Launchers pre-create VELTRO_SESSION before FORKNS so the bind
	# captures the shared slot that plan/todo legitimately require.
	# A child's /env is empty.  Its view is made inside its spawn call's,
	# whose /env is read through that call's export, in that call's
	# environment: kept, it would give a subagent the call's
	# VELTRO_SESSION to write, which the call and its other subagents
	# then read to find their stores.
	(envok, nil) := sys->stat("/env");
	if(envok >= 0) {
		envallow := "VELTRO_SESSION" :: nil;
		if(kind == Kchild)
			envallow = nil;
		err = restrictdir("/env", envallow, 0);
		if(err != nil)
			return sys->sprint("restrict /env: %s", err);
	}
	# 8. Restrict /prog to this process. The process device otherwise exposes
	# sibling namespaces, descriptors, status, stacks and writable control files.
	# Exec receives its own pre-opened wait descriptor from the trusted wrapper,
	# so it needs no /prog entries even when named shell commands are granted.
	# The spawn tool's worker is the exception: it is the parent of the
	# subagents it starts, and stops each (its whole group) by that one's
	# ctl file, so /prog stays whole for it.  It runs no code of the
	# model's; a subagent's own /prog is narrowed here like anyone's.
	(progok, nil) := sys->stat("/prog");
	if(spawnworker)
		progok = -1;
	# The name space file is opened while it can be: read when the record
	# is made, it is the name space as it then is.  (Exec's /prog is
	# emptied here, and its record had no name space in it.)
	nsfd := sys->open(sys->sprint("/prog/%d/ns", sys->pctl(0, nil)), Sys->OREAD);
	if(progok >= 0) {
		progallow: list of string;
		# The exec wrapper supplies sh with a pre-opened wait FD. Its command
		# process therefore needs no /prog entry, including the wrapper's ctl.
		if(!inlist("exec", caps.tools)) {
			pid := sys->pctl(0, nil);
			progallow = string pid :: nil;
		}
		err = restrictdir("/prog", progallow, 0);
		if(err != nil)
			return sys->sprint("restrict /prog: %s", err);
	}

	# 9. Restrict / to only Inferno system directories.
	# The emu's -r. binds #U (project root) onto / with MAFTER,
	# exposing project files (.env, .git, appl/, emu/, ...).
	# restrictdir("/", safe) replaces the root union with a shadow
	# containing only safe entries. Channels are captured at bind time,
	# so kernel device bindings (#c→/dev, #p→/prog) are preserved
	# through the shadow binds.
	# Do not expose /fd. Tool workers retain the descriptors needed internally,
	# including the tools9p reply channel, but agent code must not enumerate or
	# reopen those inherited capabilities by descriptor number.
	safe := "dev" :: "dis" :: "env" ::
		"lib" :: "n" :: "prog" :: "tmp" :: "tool" :: nil;
	# Raw IP devices are a capability, not ambient process state. Only
	# fixed-function tools that dial directly receive them. In particular, an
	# exec/shell invocation remains networkless even when the same agent also
	# has a web tool available; tools9p passes only the invoked tool in caps.
	# The spawn tool's worker, where the install audits, dials the
	# provenance store for itself and for each subagent (which keeps the
	# connection, not the network).
	if(needsnet(caps.tools) || (spawnworker && auditfd != nil)) {
		safe = "net" :: safe;
		(netaltok, nil) := sys->stat("/net.alt");
		if(netaltok >= 0)
			safe = "net.alt" :: safe;
	}
	# /mnt — application mount points (MCP adapters etc.) — only if a /mnt subtree
	# was granted in step 5b; otherwise a confined agent gets no /mnt at all.
	if(keepmnt)
		safe = "mnt" :: safe;
	# Only include /chan (Xenith 9P filesystem) if explicitly granted.
	# /chan exposes ALL window contents — without this gate, any agent
	# could read every open Xenith window regardless of namespace restriction.
	if(caps.xenith)
		safe = "chan" :: safe;
	# The phone bridge contains real SMS and call endpoints. It belongs only to
	# the fixed-function phone tools, never to caller-supplied path grants.
	if(needsphone(caps.tools)) {
		(phoneok, nil) := sys->stat("/phone");
		if(phoneok >= 0)
			safe = "phone" :: safe;
	}

	# Expose additional Inferno root-level directories from caps.paths.
	# e.g. "/appl/veltro" → add "appl" to safe, then restrict /appl to "veltro".
	# Paths under /dis/, /n/, /dev/, /lib/, /tmp/, /mnt/ are already handled
	# above. /mnt is step 5b's alone: a /mnt path it declined to grant (one
	# beneath /mnt/wallet, say) must not come back here as an extra root.
	extradirs: list of string;
	for(ep := caps.paths; ep != nil; ep = tl ep) {
		p := hd ep;
		if(len p < 2 || p[0] != '/')
			continue;
		(first, nil) := splitfirst(p[1:]);
		if(first == "")
			continue;
		# Gated roots enter safe only through their dedicated capability above.
		# A differently-cased path grant must not re-add the real root here.
		if(inlist(first, safe) || reservedroot(first))
			continue;
		if(!inlist(first, extradirs))
			extradirs = first :: extradirs;
	}
	for(ed := extradirs; ed != nil; ed = tl ed)
		safe = (hd ed) :: safe;

	{
		err = restrictdir("/", safe, 0);
	} exception e {
	"*" =>
		return sys->sprint("restrictdir / exception: %s", e);
	}
	if(err != nil)
		return sys->sprint("restrict /: %s", err);

	# Restrict /tool itself so the confined agent sees a stable capability view
	# without the generic root control file. User/UI mutations happen through the
	# trusted /mnt/toolctl* alias outside the restricted root.
	#
	# A spawned child gets none of it.  Its tools are modules it calls in
	# its own name space; the tool server here is its parent's, which runs
	# every call with the parent's grants and keeps each tool's last
	# result.  With /tool/<tool>/ctl in its view (it was: every name in
	# caps.tools is added below) a child given read and no paths read its
	# parent's files through it, and one given exec ran commands there.
	# What a child's tools read of /tool (their grants, the activity) is
	# put in files of its own.
	(toolok, nil) := sys->stat("/tool");
	if(toolok >= 0 && kind == Kchild) {
		terr := childtoolview(caps, childactivity, storekey, auditrequired);
		if(terr != nil)
			return sys->sprint("restrict /tool: %s", terr);
	} else if(toolok >= 0) {
		toolallow := "tools" :: "grantable" :: "help" :: "_registry" :: "paths" ::
			"budget" :: "activity" :: "store" :: nil;
		if(inlist("task", caps.tools))
			toolallow = "provision" :: toolallow;
		# The spawn tool asks the server whether the install audits
		# (meta/audit): its children cannot see the install's switch.
		if(spawnworker)
			toolallow = "meta" :: toolallow;
		# The delegation tool's call has the agents this agent made, each
		# one's client view at agents/<id>, mounted for the call by the
		# tool server.
		if(inlist("agent", caps.tools))
			toolallow = "agents" :: toolallow;
		for(tl2 := caps.tools; tl2 != nil; tl2 = tl tl2)
			if(!inlist(hd tl2, toolallow))
				toolallow = hd tl2 :: toolallow;
		terr := restrictdir("/tool", toolallow, 0);
		if(terr != nil)
			return sys->sprint("restrict /tool: %s", terr);
	}

	# The services granted that are not mounts (the network, the phone,
	# a file2chan server's files) are given: see notmount.
	for(sr := "net" :: "net.alt" :: "chan" :: "phone" :: nil; sr != nil; sr = tl sr)
		if(inlist(hd sr, safe) && notmount("/" + hd sr))
			services = "/" + hd sr :: services;
	if(owner)
		for(; services != nil; services = tl services) {
			err = exportpath(hd services, 0, Sys->MREPL|Sys->MCREATE);
			if(err != nil)
				return sys->sprint("serve %s: %s", hd services, err);
		}

	# Restrict each extra root-level dir to only the granted sub-paths.
	# e.g. "/appl/veltro" → restrictpath("/appl", "veltro"::nil)
	# This prevents the agent from browsing sibling dirs (e.g. /appl/cmd).
	for(ed = extradirs; ed != nil; ed = tl ed) {
		topdir := "/" + hd ed;
		subpaths := filterpaths(caps.paths, topdir + "/");
		if(subpaths != nil) {
			ederr := restrictpath(topdir, subpaths);
			if(ederr != nil)
				return sys->sprint("restrict %s: %s", topdir, ederr);
		}
	}

	# Home-directory grants must not carry authentication material. Hide both
	# credential stores after the requested /usr view has been constructed.
	for(ud := extradirs; ud != nil; ud = tl ud) {
		if(asciilower(hd ud) != "usr")
			continue;
		err = hideusercredentials("/" + hd ud);
		if(err != nil)
			return sys->sprint("restrict /%s credentials: %s", hd ud, err);
	}

	# What a path grant lends to be read, a server keeps so.
	err = lendgrants(caps, extradirs);
	if(err != nil)
		return sys->sprint("lend paths: %s", err);

	if(caps.actid >= 0 && (caps.writepaths != nil || lives != nil)) {
		werr := placewrites(caps, lives);
		if(werr != nil)
			return sys->sprint("overlay writes: %s", werr);
		# (served from before they were hidden)
		if(lives != nil && inlist("usr", extradirs)) {
			werr = hideusercredentials("/usr");
			if(werr != nil)
				return sys->sprint("restrict /usr credentials: %s", werr);
		}
	}

	# Preserve the public scratch path while giving every activity disjoint
	# backing storage. A compromised task cannot read or overwrite another
	# activity's spilled tool results, drafts, or temporary files.
	workspaceid := caps.actid;
	if(workspaceid < 0)
		workspaceid = sys->pctl(0, nil);
	scratchdir := sys->sprint("/tmp/veltro/scratch/%d", workspaceid);
	err = mkdirp(scratchdir);
	if(err != nil)
		return sys->sprint("create activity scratch: %s", err);

	# Never bind the descendant backing directory over its ancestor. Walking
	# ".." from that bind root follows the source channel back through the
	# physical /tmp hierarchy and can recover the pre-restriction root. Serve
	# the persistent backing directory through cowfs instead: its 9P navigator
	# clamps ".." at the mount root and validates every relative component.
	scratchbase := "/tmp/.veltro-ns/scratch-base";
	err = mkdirp(scratchbase);
	if(err != nil)
		return sys->sprint("create activity scratch base: %s", err);
	scratchfs := load Cowfs Cowfs->PATH;
	if(scratchfs == nil)
		return sys->sprint("cannot load scratch cowfs: %r");
	(scratchfd, scratcherr) := scratchfs->start(scratchbase, scratchdir);
	if(scratcherr != nil)
		return sys->sprint("start activity scratch: %s", scratcherr);
	if(sys->mount(scratchfd, nil, "/tmp/veltro/scratch",
		Sys->MREPL|Sys->MCREATE, nil) < 0)
		return sys->sprint("isolate activity scratch: %r");

	# Task briefs contain untrusted message bodies and user instructions. They
	# are exchanged by trusted taskboard/lucibridge processes; ordinary tools
	# must not read another activity's prompt or model selection.  The
	# task tool writes them: the directory is the owner's, so it is
	# given to it by a server.
	if(inlist("task", caps.tools)) {
		if(owner)
			err = give("/tmp/veltro/tasks");
	} else if(sys->stat("/tmp/veltro/tasks").t0 >= 0)
		err = restrictdir("/tmp/veltro/tasks", nil, 0);
	if(err != nil)
		return sys->sprint("restrict task metadata: %s", err);

	# The memory, todo and plan tools keep one store a store key
	# (memory/<key>, todo/<key>, plans/a<key>; the key is /tool/store's:
	# an activity's, or a session's of it), as the scratch is one an
	# activity: a call of any sees its own key's and no other's.  The
	# directories were whole, so one task's agent read and rewrote
	# another's memory and plans; and keyed by activity alone, every
	# session of the headless harness shared one list (#1403).
	# Each store is the owner's directory, given to the tool by a server.
	if(storekey != nil) {
		stores := array[] of {
			("memory", "memory", storekey),
			("todo", "todo", storekey),
			("plan", "plans", "a" + storekey),
		};
		for(si := 0; si < len stores; si++) {
			(tool, dir, own) := stores[si];
			if(!inlist(tool, caps.tools))
				continue;
			dir = "/tmp/veltro/" + dir;
			err = mkdirp(dir + "/" + own);
			if(err == nil)
				err = restrictdir(dir, own :: nil, 1);
			if(err == nil && owner)
				err = give(dir + "/" + own);
			if(err != nil)
				return sys->sprint("restrict agent %s: %s", tool, err);
		}
	}

	err = restrictdir("/tmp/veltro", tmpveltroallow(caps), 1);
	if(err != nil)
		return sys->sprint("restrict /tmp/veltro: %s", err);
	# A grant there for writing, with no activity to stage it for, is
	# written where it is: the owner's directory, given by a server.
	err = restricttmpveltrogrants(caps, owner && caps.actid < 0);
	if(err != nil)
		return sys->sprint("restrict /tmp/veltro: %s", err);
	if(hidemetadata) {
		err = restrictdir("/tmp/veltro/.ns", nil, 0);
		if(err != nil)
			return sys->sprint("hide namespace manifest: %s", err);
	}

	# Provenance (INFR-355): record this restriction while the trusted
	# /tmp/.veltro-ns tree is still reachable (step 10 hides it). The
	# manifest lands in AUDIT_DIR and, when the install audits, its hash
	# is sealed into /mnt/audit — the sink was bound by the caps grant
	# above, so the record comes from inside the restricted namespace.
	# ops are consumed newest-first (emitauditlog reverses them).
	auditops := "restrict /tmp -> veltro (final, after this manifest)" ::
		"effectivepath=/tmp/veltro/scratch perm=cow" ::
		("shellcmds=" + joincsv(caps.shellcmds)) ::
		("writepaths=" + joincsv(caps.writepaths)) ::
		("livepaths=" + joincsv(caps.livepaths)) ::
		("paths=" + joincsv(caps.paths)) ::
		("tools=" + joincsv(caps.tools)) :: nil;
	if(hidemetadata)
		auditops = "restrict /tmp/veltro/.ns -> empty" :: auditops;
	# A child's capabilities carry no activity (it stages nothing): its
	# record is its parent's activity's, as its /tool said.
	recactid := caps.actid;
	if(kind == Kchild && recactid < 0 && alldigits(childactivity))
		recactid = int childactivity;
	if(emitauditlogto(sys->sprint("%d", sys->pctl(0, nil)), recactid, auditops, auditfd, 0, nsfd) != 0 &&
	   auditrequired)
		return "required namespace audit write failed";
	auditfd = nil;
	nsfd = nil;

	# A subagent (spawn) makes its name space from inside this one, as
	# none: its shadows, its /tool files and its scratch's base go in a
	# /tmp/.veltro-ns that is this name space's own, a directory of the
	# owner's given by a server.  (A subagent's own /tmp is a shadow it
	# made there, which it can write.)
	subfd: ref Sys->FD;
	if(owner && inlist("spawn", caps.tools)) {
		subdir: string;
		(subdir, err) = freshshadow();
		if(err == nil)
			(subfd, err) = startexport(subdir, 0, Sys->FORKNS|Sys->NEWENV);
		if(err != nil)
			return sys->sprint("serve subagent name spaces: %s", err);
	}

	# Where builtns names the view's root once /tmp is narrowed: a
	# directory holding it alone, as root, the process's dot until then.
	(top, terr) := freshshadow();
	if(terr == nil && sys->create(top + "/root", Sys->OREAD, DIR_MODE) == nil)
		terr = sys->sprint("cannot create %s/root: %r", top);
	if(terr == nil && sys->bind("/", top + "/root", Sys->MREPL) < 0)
		terr = sys->sprint("cannot bind / on %s/root: %r", top);
	if(terr == nil && sys->chdir(top) < 0)
		terr = sys->sprint("cannot enter %s: %r", top);
	if(terr != nil)
		return "build the name space: " + terr;

	# 10. Restrict /tmp last. All bind-replace shadows and COW mounts must be
	# constructed first; their backing channels remain valid after the trusted
	# /tmp/.veltro-ns tree is hidden. Agents retain only their workspace.
	err = restrictdir("/tmp", "veltro" :: nil, 1);
	if(err != nil)
		return sys->sprint("restrict /tmp: %s", err);
	if(subfd != nil) {
		sys->create("/tmp/.veltro-ns", Sys->OREAD, DIR_MODE);
		if(sys->mount(subfd, nil, "/tmp/.veltro-ns", Sys->MREPL|Sys->MCREATE, nil) < 0)
			return sys->sprint("serve subagent name spaces: %r");
	}

	return nil;
}

# /tool/store's key, if there is a /tool with one: digits, or digits, a
# dot and digits (activity.session).  nil otherwise.
toolstorekey(): string
{
	k := readfile("/tool/store");
	while(len k > 0 && (k[len k - 1] == '\n' || k[len k - 1] == ' '))
		k = k[0:len k - 1];
	if(validstorekey(k))
		return k;
	return nil;
}

validstorekey(k: string): int
{
	for(i := 0; i < len k; i++)
		if(k[i] == '.')
			return alldigits(k[0:i]) && alldigits(k[i+1:]);
	return alldigits(k);
}

alldigits(s: string): int
{
	if(len s == 0 || len s > 9)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

joincsv(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l) {
		if(s != "")
			s += ",";
		s += hd l;
	}
	return s;
}

tmpveltroallow(caps: ref Capabilities): list of string
{
	# .ns contains the namespace manifest consumed by Lucifer's context view.
	# It is application metadata, not authority: hiding it prevents tools9p's
	# post-restrict emitmanifest() from writing the live namespace description.
	allow := ".ns" :: "scratch" :: nil;

	for(p := filterpaths(caps.paths, "/tmp/veltro/"); p != nil; p = tl p) {
		(first, nil) := splitfirst(hd p);
		if(first != "" && !inlist(first, allow))
			allow = first :: allow;
	}

	if(inlist("task", caps.tools))
		allow = "tasks" :: allow;
	if(inlist("memory", caps.tools))
		allow = "memory" :: allow;
	if(inlist("plan", caps.tools))
		allow = "plans" :: allow;
	if(inlist("todo", caps.tools))
		allow = "todo" :: "todo.txt" :: allow;

	return allow;
}

# Path grants under /tmp/veltro.  tmpveltroallow puts each grant's first
# component in the view, whole and writable, which is right for a tool's
# own state and wrong for a grant: /tmp/veltro/proj/a showed all of proj,
# and a grant /tool/paths called ro could be written.  Each is cut down
# to what was granted, and lent to be read unless it is to be written;
# with direct, a directory to be written is given (give), not staged.
restricttmpveltrogrants(caps: ref Capabilities, direct: int): string
{
	tops: list of string;
	for(p := filterpaths(caps.paths, "/tmp/veltro/"); p != nil; p = tl p) {
		(first, nil) := splitfirst(hd p);
		if(first == "" || first == "scratch" || first == ".ns" || inlist(first, tops))
			continue;
		# a tool's own state, whole, when the tool is there to use it
		if((first == "memory" && inlist("memory", caps.tools)) ||
		   (first == "plans" && inlist("plan", caps.tools)) ||
		   ((first == "todo" || first == "todo.txt") && inlist("todo", caps.tools)) ||
		   (first == "tasks" && inlist("task", caps.tools)))
			continue;
		tops = first :: tops;
	}
	for(; tops != nil; tops = tl tops) {
		top := "/tmp/veltro/" + hd tops;
		(ok, nil) := sys->stat(top);
		if(ok < 0)
			continue;
		err: string;
		if(inlist(top, caps.paths))
			err = tmpgrant(top, caps.writepaths, direct);
		else
			err = drillgrant(top, filterpaths(caps.paths, top + "/"), caps.writepaths, direct);
		if(err != nil)
			return err;
	}
	return nil;
}

# dir shows only the granted names beneath it; a name granted whole is
# lent to be read unless it is to be written.
drillgrant(dir: string, subs: list of string, wpaths: list of string, direct: int): string
{
	allow: list of string;
	for(p := subs; p != nil; p = tl p) {
		(first, nil) := splitfirst(hd p);
		if(first != "" && !inlist(first, allow))
			allow = first :: allow;
	}
	err := restrictdir(dir, allow, 0);
	if(err != nil)
		return err;
	for(; allow != nil; allow = tl allow) {
		child := dir + "/" + hd allow;
		(ok, nil) := sys->stat(child);
		if(ok < 0)
			continue;
		if(inlist(hd allow, subs))
			err = tmpgrant(child, wpaths, direct);
		else {
			rest: list of string;
			for(q := subs; q != nil; q = tl q) {
				(first, more) := splitfirst(hd q);
				if(first == hd allow && more != "")
					rest = more :: rest;
			}
			err = drillgrant(child, rest, wpaths, direct);
		}
		if(err != nil)
			return err;
	}
	return nil;
}

tmpgrant(path: string, wpaths: list of string, direct: int): string
{
	for(; wpaths != nil; wpaths = tl wpaths)
		if(pathwithin(hd wpaths, path)) {
			(ok, d) := sys->stat(path);
			if(direct && ok >= 0 && (d.mode & Sys->DMDIR))
				return give(path);
			return nil;
		}
	return lendpath(path);
}

# A spawned child's /tool: files of its own, saying what it holds, where
# its parent's tool server was.  Made in the trusted backing tree, which
# the last step hides.
childtoolview(caps: ref Capabilities, activity, store: string, auditrequired: int): string
{
	base := "/tmp/.veltro-ns/tool";
	err := mkdirp(base);
	if(err != nil)
		return err;
	dir := "";
	for(try := 0; try < 100000 && dir == ""; try++) {
		name := sys->sprint("%s/%d-%d-%d", base, sys->pctl(0, nil), shadowseq++, sys->millisec());
		if(sys->stat(name).t0 >= 0)
			continue;
		fd := sys->create(name, Sys->OREAD, DIR_MODE);
		if(fd != nil)
			dir = name;
		else if(sys->stat(name).t0 < 0)
			break;
	}
	if(dir == "")
		return sys->sprint("cannot create %s: %r", base);
	tools := "";
	for(t := caps.tools; t != nil; t = tl t)
		tools += hd t + "\n";
	# A child writes nowhere but its scratch: its grants are lent to
	# be read, whatever its parent may do with the same path.
	paths := "/tmp/veltro/scratch cow";
	for(p := caps.paths; p != nil; p = tl p)
		if(hd p != "/tmp/veltro/scratch" && hd p != Audit->LOGFILE)
			paths += "\n" + hd p + " ro";
	asw := "off\n";
	if(auditrequired)
		asw = "required\n";
	fd := sys->create(dir + "/meta", Sys->OREAD, DIR_MODE);
	if(fd == nil)
		return sys->sprint("cannot create %s/meta: %r", dir);
	fd = nil;
	files := array[] of {
		("tools", tools),
		("_registry", joinsp(caps.tools)),
		("paths", paths),
		("budget", ""),
		("grantable", ""),
		("activity", activity),
		("store", store),
		("meta/role", "child\n"),
		("meta/nodevs", "set\n"),
		("meta/audit", asw),
	};
	for(i := 0; i < len files; i++) {
		(name, text) := files[i];
		if((name == "activity" || name == "store") && text == "")
			continue;
		fd = sys->create(dir + "/" + name, Sys->OWRITE, 8r444);
		if(fd == nil)
			return sys->sprint("cannot create %s/%s: %r", dir, name);
		b := array of byte text;
		if(len b > 0 && sys->write(fd, b, len b) != len b)
			return sys->sprint("cannot write %s/%s: %r", dir, name);
		fd = nil;
	}
	# The child's to read: it made these files where it can write.
	return lend(dir, "/tool");
}

joinsp(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l) {
		if(s != "")
			s += " ";
		s += hd l;
	}
	return s;
}

# Filter paths that start with a given prefix, stripping the prefix.
# E.g., filterpaths(("/n/local/Users/pdfinn/tmp"::nil), "/n/local/")
# returns ("Users/pdfinn/tmp"::nil)
hideusercredentials(root: string): string
{
	fd := sys->open(root, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			if((dirs[i].mode & Sys->DMDIR) == 0)
				continue;
			for(c := "keyring" :: "secstore" :: nil; c != nil; c = tl c) {
				p := root + "/" + dirs[i].name + "/" + hd c;
				(ok, d) := sys->stat(p);
				if(ok >= 0 && (d.mode & Sys->DMDIR)) {
					err := restrictdir(p, nil, 0);
					if(err != nil)
						return err;
				}
			}
		}
	}
	return nil;
}

filterpaths(paths: list of string, prefix: string): list of string
{
	result: list of string;
	plen := len prefix;
	for(; paths != nil; paths = tl paths) {
		p := hd paths;
		if(len p > plen && p[0:plen] == prefix)
			result = p[plen:] :: result;
	}
	return result;
}

# Restrict /n/local to only the granted host paths.
# Each path is relative to /n/local/ (e.g., "Users/pdfinn/tmp").
# Drills down component by component using restrictdir().
restrictlocal(paths: list of string): string
{
	err := restrictpath("/n/local", paths);
	if(err != nil)
		return err;
	return nil;
}

# The UI as a tool other than task has it: its own activity, and of
# that what the UI tools use (what is presented, the context zone, the
# label, status and urgency), never a conversation.  Every activity's
# files were there, each with the input file its agent reads the user's
# words from: a tool that writes a path it is given wrote "/promote"
# into a task's.  The activity is the capabilities' (a child's is its
# parent's, as /tool/activity has it); current, which names the activity
# on show, reads as the tool's own, so a tool that asks it acts on its
# own agent's activity and not on whichever the user is looking at.
ownactivity(actid, kind: int): string
{
	if(actid < 0 && kind == Kchild) {
		a := readfile("/tool/activity");
		while(len a > 0 && a[len a - 1] == '\n')
			a = a[0:len a - 1];
		if(alldigits(a))
			actid = int a;
	}
	if(actid < 0)
		return nil;	# no activity to keep it to: as it was
	if(sys->stat("/mnt/ui/activity").t0 < 0)
		return nil;	# no UI served there
	own := string actid;
	# current is a file of a directory lent to be read: the name space
	# that follows cannot write it, whoever made it.
	(curdir, err) := freshshadow();
	if(err != nil)
		return err;
	fd := sys->create(curdir + "/current", Sys->OWRITE, 8r444);
	if(fd == nil)
		return sys->sprint("cannot create %s/current: %r", curdir);
	sys->fprint(fd, "%s\n", own);
	fd = nil;
	err = restrictdir("/mnt/ui/activity", own :: "current" :: nil, 0);
	if(err != nil)
		return err;
	if(sys->stat("/mnt/ui/activity/current").t0 >= 0) {
		err = lend(curdir, curdir);
		if(err != nil)
			return err;
		if(sys->bind(curdir + "/current", "/mnt/ui/activity/current", Sys->MREPL) < 0)
			return sys->sprint("cannot replace /mnt/ui/activity/current: %r");
	}
	if(sys->stat("/mnt/ui/activity/" + own).t0 >= 0) {
		err = restrictdir("/mnt/ui/activity/" + own,
			"presentation" :: "context" :: "label" :: "status" :: "urgency" :: nil, 0);
		if(err != nil)
			return err;
	}
	return nil;
}

restrictwallet(): string
{
	accts := walletaccounts();
	allow := "accounts" :: "default" :: "network" :: nil;
	for(a := accts; a != nil; a = tl a)
		if(!inlist(hd a, allow))
			allow = hd a :: allow;

	err := restrictdir("/mnt/wallet", allow, 0);
	if(err != nil)
		return err;

	# No "sign": raw hash signing is a blind oracle over the spend key
	# and would let an agent authorize arbitrary transfers outside the
	# budget/approval policy.  Agents get "authorize" (structured,
	# policy-checked EIP-3009 requests) and "pay" (proposals) instead.
	acctallow := "address" :: "balance" :: "chain" ::
		"pay" :: "authorize" :: "history" :: nil;
	for(a = accts; a != nil; a = tl a) {
		err = restrictdir("/mnt/wallet/" + hd a, acctallow, 1);
		if(err != nil) {
			# Not left half made: the accounts not yet narrowed
			# still have their ctl.  The caller refuses the whole
			# name space on this error; the view is emptied all the
			# same, so that it is not usable if one does not.
			if(restrictdir("/mnt/wallet", nil, 0) != nil)
				sys->bind("/dev/null", "/mnt/wallet", Sys->MREPL);
			return err;
		}
	}
	return nil;
}

walletaccounts(): list of string
{
	fd := sys->open("/mnt/wallet/accounts", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	s := string buf[:n];
	(nil, toks) := sys->tokenize(s, " \t\r\n");
	out: list of string;
	# An account's name is an entry of the wallet's root beside the
	# wallet's own files.  The list is the server's word: an account
	# named for one of those files put that file (the trusted ctl, the
	# approval queue) in the agent's view.  wallet9p makes no such
	# account; the view does not depend on it.
	own := "ctl" :: "accounts" :: "default" :: "new" :: "pending" :: "network" :: "event" :: nil;
	for(; toks != nil; toks = tl toks) {
		name := hd toks;
		if(safename(name) && !inlist(name, own) && !inlist(name, out))
			out = name :: out;
	}
	return out;
}

safename(s: string): int
{
	if(s == nil || s == "" || s == "." || s == "..")
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '/')
			return 0;
	return 1;
}

# Recursively restrict a directory to only the granted subpaths.
# paths are relative to dir (e.g., "pdfinn/tmp" relative to "/n/local/Users").
# At each level, extracts unique first components as the allowlist,
# then recurses for deeper components.
restrictpath(dir: string, paths: list of string): string
{
	# Pass 1: collect unique first components
	allow: list of string;
	for(p := paths; p != nil; p = tl p) {
		(first, nil) := splitfirst(hd p);
		if(!inlist(first, allow))
			allow = first :: allow;
	}

	err := restrictdir(dir, allow, 0);
	if(err != nil)
		return err;

	# Pass 2: for each first component, collect subpaths and recurse.
	# One granted whole is whole, with grants inside it or not (granted
	# a folder and one in it, an agent had the one in it and no more).
	for(a := allow; a != nil; a = tl a) {
		name := hd a;
		if(inlist(name, paths))
			continue;
		subpaths: list of string;
		for(q := paths; q != nil; q = tl q) {
			(first, rest) := splitfirst(hd q);
			if(first == name && rest != "")
				subpaths = rest :: subpaths;
		}
		if(subpaths != nil) {
			serr := restrictpath(dir + "/" + name, subpaths);
			if(serr != nil)
				return serr;
		}
	}

	return nil;
}

# Check if string is in a list
inlist(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

dropname(s: string, l: list of string): list of string
{
	out: list of string;
	for(; l != nil; l = tl l)
		if(hd l != s)
			out = hd l :: out;
	return out;
}

denymcptools(deny: list of string): string
{
	fd := sys->open("/mnt/mcp", Sys->OREAD);
	if(fd == nil)
		return nil;	# no MCP servers mounted — nothing to deny
	# Collect server names first; we re-bind tools/ dirs below and shouldn't
	# hold a read fd on the parent across those binds.
	servers: list of string;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(dirs[i].mode & Sys->DMDIR)
				servers = dirs[i].name :: servers;
	}
	fd = nil;
	for(sl := servers; sl != nil; sl = tl sl) {
		err := restrictmcptools("/mnt/mcp/" + hd sl + "/tools", deny);
		if(err != nil)
			return err;
	}
	return nil;
}

restrictmcptools(toolsdir: string, deny: list of string): string
{
	fd := sys->open(toolsdir, Sys->OREAD);
	if(fd == nil)
		return nil;	# server exposes no tools/ — nothing to do
	allow: list of string;
	denied := 0;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			name := dirs[i].name;
			if(inlist(name, deny))
				denied++;
			else
				allow = name :: allow;
		}
	}
	fd = nil;
	if(denied == 0)
		return nil;	# nothing denied here — leave tools/ as-is
	return restrictdir(toolsdir, allow, 0);
}

needsnet(tools: list of string): int
{
	networktools := "browse" :: "git" :: "http" :: "payfetch" ::
		"webfetch" :: "websearch" :: nil;
	for(; tools != nil; tools = tl tools)
		if(inlist(hd tools, networktools))
			return 1;
	return 0;
}

needsui(tools: list of string): int
{
	uitools := "gap" :: "keyring" :: "launch" :: "present" ::
		"spawn" :: "task" :: nil;
	for(; tools != nil; tools = tl tools)
		if(inlist(hd tools, uitools))
			return 1;
	return 0;
}

needsphone(tools: list of string): int
{
	phone := "sms" :: "dial" :: "contacts" :: nil;
	for(; tools != nil; tools = tl tools)
		if(inlist(hd tools, phone))
			return 1;
	return 0;
}

# Split a path into first component and rest.
# "Users/pdfinn/tmp" → ("Users", "pdfinn/tmp")
# "tmp" → ("tmp", "")
splitfirst(p: string): (string, string)
{
	for(i := 0; i < len p; i++) {
		if(p[i] == '/')
			return (p[0:i], p[i+1:]);
	}
	return (p, "");
}

pathwithin(grant, want: string): int
{
	if(grant == want)
		return 1;
	if(len want > len grant && want[0:len grant] == grant && want[len grant] == '/')
		return 1;
	return 0;
}

validatepaths(paths: list of string, what: string, tools: list of string): string
{
	for(; paths != nil; paths = tl paths) {
		p := hd paths;
		err := validatepath(p);
		if(err != nil)
			return sys->sprint("invalid %s %s: %s", what, p, err);
		if(!grantpathallowed(p, tools))
			return sys->sprint("invalid %s %s: privileged path not grantable", what, p);
		# A service's mount is named in lower case, and its narrowing
		# (msg's read surface, the wallet's, the audit sink) is found by
		# that name.  On a host whose file names fold case /mnt/Msg is
		# the same directory under a name no narrowing knows.
		if(len p > 5 && asciilower(p[0:5]) == "/mnt/") {
			(first, nil) := splitfirst(p[5:]);
			if(p[0:5] != "/mnt/" || first != asciilower(first))
				return sys->sprint("invalid %s %s: a service mount is named in lower case", what, p);
		}
	}
	return nil;
}

validatecapnames(names: list of string, what: string): string
{
	for(; names != nil; names = tl names) {
		n := hd names;
		if(!validcapname(n))
			return sys->sprint("invalid %s %s: must be a simple capability name", what, n);
	}
	return nil;
}

# A tool's name becomes an entry of /tool beside the server's own files:
# one named for a control file kept that file in the worker's view.
validatetoolnames(names: list of string): string
{
	reserved := "ctl" :: "ns" :: "event" :: "view" :: "provision" :: "meta" :: "agents" :: "tree" ::
		"tools" :: "grantable" :: "help" :: "_registry" :: "paths" ::
		"budget" :: "activity" :: nil;
	for(; names != nil; names = tl names)
		if(inlist(asciilower(hd names), reserved))
			return sys->sprint("invalid tool %s: the name of a file of the tool server", hd names);
	return nil;
}

# What a spawned child may not be granted, whatever its parent holds.  The
# paths are the model's own request.  The model service is the harness's:
# a child talks to the one session opened for it, through files opened
# before its name space is made, and the mount itself holds every other
# session's conversation.  (The coordinator is granted it; a child asked
# for it and got it.)  The rest of the harness's mounts are refused to
# everyone by privilegedcontrolpath.
validatechildpaths(paths: list of string): string
{
	for(; paths != nil; paths = tl paths) {
		p := asciilower(hd paths);
		if(p == "/mnt/llm" || prefix(p, "/mnt/llm/") ||
		   p == "/mnt/veltro" || prefix(p, "/mnt/veltro/"))
			return sys->sprint("invalid path %s: a subagent is not granted the agent's own services", hd paths);
	}
	return nil;
}

# Tools whose effect needs the user's approval: the coordinator asks
# before its agent's call of one runs.  A child calls its tools as
# modules, which no coordinator sees, so it holds none of them, whatever
# the delegation budget says.  Which they are is what the coordinator
# goes by (gatedtool): a tool that exports effect.
validatechildtools(tools: list of string): string
{
	for(; tools != nil; tools = tl tools)
		if(gatedtool(hd tools))
			return sys->sprint("invalid tool %s: its effect needs the user's approval, which a subagent's calls do not pass", hd tools);
	return nil;
}

TOOLMANIFESTS: con "/lib/veltro/nsaudit/authorities";

toolmanifest(name: string): (string, list of string, list of string)
{
	if(!validcapname(name) || asciilower(name) != name)
		return (sys->sprint("%s is not a tool name", name), nil, nil);
	if(attrdb == nil) {
		attrdb = load Attrdb Attrdb->PATH;
		if(attrdb == nil)
			return (sys->sprint("cannot load %s: %r", Attrdb->PATH), nil, nil);
		if((e := attrdb->init()) != nil) {
			attrdb = nil;
			return ("attrdb: " + e, nil, nil);
		}
	}
	path := TOOLMANIFESTS + "/" + name;
	if(sys->stat(path).t0 < 0)
		return (sys->sprint("no authority manifest %s", path), nil, nil);
	db := Db.open(path);
	if(db == nil)
		return (sys->sprint("cannot read %s: %r", path), nil, nil);
	(e, nil) := db.find(nil, "tool");
	if(e == nil)
		return (sys->sprint("%s has no tool= entry", path), nil, nil);
	if(e.findfirst("tool") != name)
		return (sys->sprint("%s describes tool %s, not %s", path, e.findfirst("tool"), name), nil, nil);
	return (nil, manifestwords(e.findfirst("authorities")), manifestwords(e.findfirst("paths")));
}

manifestwords(s: string): list of string
{
	(nil, l) := sys->tokenize(s, " \t\n");
	return l;
}

# The harness (veltrosrv) asks the user before a call of any tool whose
# module exports effect, the tool's own account of what a call does
# outside the name space; this asks the same of the same module, where
# a child's tools are loaded from, so a tool gated there is one no child
# is given.  It was a list of names (sms, dial, task): the browser, whose
# posts the harness asks about, and any tool found in the name space
# that exports effect, were given to a child, whose calls no one is
# asked about.  Those three are answered by name too, wherever their
# modules are not to be seen.  (task is gated for promote, which applies
# a task's staged changes to the user's files.)
EffectTool: module {
	init:	fn(): string;
	effect:	fn(args: string): (string, string, string);
};
TOOLDIR: con "/dis/veltro/tools";

# Never called.  A load checks a module against the functions of the
# module type that the loading file names, and no others: with neither
# named here every tool loaded as an EffectTool.  These are the two the
# harness names, so the same modules load for both.
effectnames(m: EffectTool): string
{
	e := m->init();
	if(e == nil)
		(e, nil, nil) = m->effect(e);
	return e;
}

gatedtool(name: string): int
{
	name = asciilower(name);
	if(name == "sms" || name == "dial" || name == "task")
		return 1;
	if(!validcapname(name))
		return 0;
	path := TOOLDIR + "/" + name + ".dis";
	m := load EffectTool path;
	return m != nil;
}

validcapname(n: string): int
{
	if(n == nil || n == "" || n == "." || n == "..")
		return 0;
	for(i := 0; i < len n; i++) {
		c := n[i];
		if((c >= 'a' && c <= 'z') ||
		   (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') ||
		   c == '_' || c == '-')
			continue;
		return 0;
	}
	return 1;
}

validatepath(p: string): string
{
	if(p == nil || len p == 0)
		return "empty path";
	if(p[0] != '/')
		return "path must be absolute";
	if(p == "/")
		return "root path is not grantable";
	for(ci := 0; ci < len p; ci++)
		if(p[ci] == ' ' || p[ci] == '\n' || p[ci] == '\r' ||
		   p[ci] == '\t' || p[ci] == ',' || p[ci] == '=')
			return "path contains control delimiter";

	start := 1;
	for(i := 1; i <= len p; i++) {
		if(i == len p || p[i] == '/') {
			comp := p[start:i];
			if(comp == "")
				return "empty path component";
			if(comp == "." || comp == "..")
				return "dot path component";
			start = i + 1;
		}
	}
	return nil;
}

grantpathallowed(path: string, tools: list of string): int
{
	check := asciilower(path);
	if(privilegedcontrolpath(check, tools))
		return 0;
	if(directmailsendpath(check))
		return 0;
	if(ambientauthoritypath(check))
		return 0;
	return 1;
}

asciilower(s: string): string
{
	r := s;
	for(i := 0; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
}

ambientauthoritypath(path: string): int
{
	if(path == "/chan" || prefix(path, "/chan/") ||
	   path == "/fd" || prefix(path, "/fd/"))
		return 1;
	if(path == "/usr")
		return 1;
	return (pathhascomponent(path, "keyring") || pathhascomponent(path, "secstore")) &&
		(path == "/keyring" || prefix(path, "/keyring/") ||
		 path == "/secstore" || prefix(path, "/secstore/") ||
		 prefix(path, "/usr/") || prefix(path, "/mnt/"));
}

privilegedcontrolpath(path: string, tools: list of string): int
{
	path = asciilower(path);
	if(ambientauthoritypath(path))
		return 1;
	dangerous := array[] of {
		"/tool/ctl",
		"/tool/ns",
		"/tool/event",
		"/tool/view",
		"/mnt/toolctl",
		"/mnt/toolctl/ctl",
		"/mnt/factotum",
		"/mnt/ui/ctl",
		"/mnt/msg/ctl",
		"/mnt/msg/pending",
		"/mnt/msg/approve",
		"/mnt/msg/deny",
		"/mnt/cal/pending",
		"/mnt/cal/approve",
		"/mnt/cal/deny",
		"/mnt/wallet/ctl",
		"/mnt/wallet/pending",
		"/mnt/wallet/new",
		"/n/wallet/ctl",
		"/n/wallet/pending",
		"/n/wallet/new",
	};
	for(i := 0; i < len dangerous; i++)
		if(path == dangerous[i] || prefix(path, dangerous[i] + "/"))
			return 1;
	# Each tools9p instance also publishes its trusted controller as
	# /mnt/toolctl.<id>.  Treat numbered aliases exactly like the canonical
	# mount; otherwise a caller can grant the same controller under a name the
	# policy did not recognise.
	if(prefix(path, "/mnt/toolctl."))
		return 1;
	if(reservedrootpath(path) || controlaliaspath(path))
		return 1;
	if(walletcontrolpath(path))
		return 1;
	if(cameradevicepath(path))
		return 1;
	if(ftreecontrolpath(path))
		return 1;
	if(tmpveltrointernalpath(path))
		return 1;
	if(tmpveltrotoolstate(path, tools))
		return 1;
	if(appipccontrolpath(path) && !appipctoolpath(path, tools))
		return 1;
	if(uiagentcontrolpath(path))
		return 1;
	if(llmctlcontrolpath(path))
		return 1;
	if(auditcontrolpath(path))
		return 1;
	if(calendarcontrolpath(path))
		return 1;
	if(slackcontrolpath(path))
		return 1;
	if(fixedservicecontrolpath(path))
		return 1;
	return 0;
}

reservedroot(first: string): int
{
	first = asciilower(first);
	return first == "mnt" || first == "chan" || first == "phone" ||
		first == "net" || first == "net.alt" || first == "fd";
}

reservedrootpath(path: string): int
{
	return path == "/mnt" ||
		path == "/chan" || prefix(path, "/chan/") ||
		path == "/fd" || prefix(path, "/fd/");
}

controlaliaspath(path: string): int
{
	return prefix(path, "/mnt/toolctl.") || prefix(path, "/tool.");
}

policyroot(path: string): int
{
	case asciilower(path) {
	"/dev" or "/dis" or "/env" or "/lib" or "/n" or "/n/local" or "/prog" or
	"/tmp" or "/tmp/veltro" or "/tool" or "/mnt" or "/chan" or "/fd" or
	"/phone" or "/net" or "/net.alt" =>
		return 1;
	}
	return 0;
}

#
# Exported (NsConstruct->walletcontrolpath) so every namespace gate
# uses ONE definition of this predicate; tools9p calls this rather
# than keeping its own copy.
#
# "sign" is listed even though wallet9p no longer serves that file:
# the guard costs nothing and keeps the oracle closed if it is ever
# reintroduced.
#
# The camera's hardware: the receiver (camera(3)) and the I2C bus the
# sensor is driven over (i2c(3)). Whoever has these can power the
# sensor, reprogram it and take its frames whatever any feed says. An
# agent that needs vision is given a video feed (camsrv(4) at
# /mnt/video), never the device under it (infernode-os/infernode#1005).
#
cameradevicepath(path: string): int
{
	return path == "/dev/unicam" || prefix(path, "/dev/unicam/") ||
		path == "/dev/i2c0ctl" || path == "/dev/i2c0data";
}

walletcontrolpath(path: string): int
{
	# /n/wallet is where wallet9p mounted before INFR-400; it stays denied.
	if(!prefix(path, "/mnt/wallet/") && !prefix(path, "/n/wallet/"))
		return 0;
	if(componentcount(path) < 4)
		return 0;
	# Per-account ctl (budget/approval config) and sign (blind signing
	# oracle over the spend key) are trusted controller surfaces.
	return pathhascomponent(path, "ctl") || pathhascomponent(path, "sign");
}

ftreecontrolpath(path: string): int
{
	# ftree is a trusted user namespace browser. Its ctl (#sftree, mounted at
	# /mnt/ftree) binds and unmounts in ftree's name space: never an agent grant.
	return path == "/mnt/ftree" || prefix(path, "/mnt/ftree/");
}

tmpveltrointernalpath(path: string): int
{
	# Internal Veltro state roots are managed by trusted code. Exposing them as
	# path grants lets an agent spoof manifests, tamper with COW overlays, or
	# read/write task briefs outside the task tool's mediation.
	return path == "/tmp/veltro/.ns" || prefix(path, "/tmp/veltro/.ns/") ||
		path == "/tmp/veltro/cow" || prefix(path, "/tmp/veltro/cow/") ||
		path == "/tmp/veltro/tasks" || prefix(path, "/tmp/veltro/tasks/");
}

# The memory, plan and todo tools keep the agent's own state here, and
# each is given its directory by its tool.  As a path grant it handed
# that state, whole and writable, to tools that are not the one: a child
# given read and /tmp/veltro/memory/x had its parent's memory.
tmpveltrotoolstate(path: string, tools: list of string): int
{
	if(path == "/tmp/veltro/memory" || prefix(path, "/tmp/veltro/memory/"))
		return !inlist("memory", tools);
	if(path == "/tmp/veltro/plans" || prefix(path, "/tmp/veltro/plans/"))
		return !inlist("plan", tools);
	if(path == "/tmp/veltro/todo.txt" || prefix(path, "/tmp/veltro/todo.txt/"))
		return !inlist("todo", tools);
	return 0;
}

appipccontrolpath(path: string): int
{
	# App IPC roots are controlled through their fixed-function tools. A raw
	# path grant would let generic filesystem/shell tools drive the app protocol.
	return path == "/mnt/charon" || prefix(path, "/mnt/charon/") ||
		path == "/tmp/veltro/browser" || prefix(path, "/tmp/veltro/browser/") ||
		path == "/mnt/editor" || prefix(path, "/mnt/editor/") ||
		path == "/mnt/shell" || prefix(path, "/mnt/shell/") ||
		path == "/mnt/fractal" || prefix(path, "/mnt/fractal/") ||
		path == "/mnt/man" || prefix(path, "/mnt/man/");
}

appipctoolpath(path: string, tools: list of string): int
{
	# These are not user-delegatable filesystem grants. tools9p derives them
	# only for the matching fixed-function tool invocation, so generic tools in
	# the same server cannot reuse them.
	if((path == "/mnt/charon" || prefix(path, "/mnt/charon/")) &&
	   inlist("charon", tools))
		return 1;
	if((path == "/mnt/editor" || prefix(path, "/mnt/editor/")) &&
	   inlist("editor", tools))
		return 1;
	if((path == "/mnt/shell" || prefix(path, "/mnt/shell/")) &&
	   inlist("shell", tools))
		return 1;
	if((path == "/mnt/fractal" || prefix(path, "/mnt/fractal/")) &&
	   inlist("fractal", tools))
		return 1;
	if((path == "/mnt/man" || prefix(path, "/mnt/man/")) &&
	   inlist("man", tools))
		return 1;
	return 0;
}

uiagentcontrolpath(path: string): int
{
	# UI authority is derived from fixed-function tools by needsui(), never from
	# caller-supplied paths that generic filesystem or shell tools can reuse.
	return path == "/mnt/ui" || prefix(path, "/mnt/ui/");
}

llmctlcontrolpath(path: string): int
{
	# /llm is the Settings bridge to host llmctl. The root contains ctl, so a
	# broad path grant is administrative authority. Exact status reads may be
	# granted separately if a future tool needs health visibility.
	return path == "/llm" || path == "/llm/ctl" || prefix(path, "/llm/ctl/");
}

auditcontrolpath(path: string): int
{
	# Audit subjects should receive only the append endpoint they need:
	# /mnt/audit/log. Broad roots expose chain history and ctl checkpoints.
	return path == "/mnt/audit" ||
		path == "/mnt/audit/ctl" || prefix(path, "/mnt/audit/ctl/") ||
		path == "/mnt/audit/chain" || prefix(path, "/mnt/audit/chain/");
}

slackcontrolpath(path: string): int
{
	# slack9p(4): ctl connects workspaces with the user's tokens; a
	# workspace's directory, its channels/ and dm/ hold every
	# conversation's post, so a grant of one would let an agent write
	# anywhere as the user.  A conversation's own directory, or its
	# feed, history or post, is granted by name; event is read-only.
	if(path == "/mnt/slack" || path == "/mnt/slack/ctl")
		return 1;
	if(prefix(path, "/mnt/slack/") && componentcount(path) <= 4 &&
	   !(componentcount(path) == 4 && pathhascomponent(path, "event")))
		return 1;
	return 0;
}

calendarcontrolpath(path: string): int
{
	# Calendar depth grants may name exact read/query subtrees, but the scaffold's
	# root and account roots include writable ctl siblings that configure CalDAV.
	if(path == "/mnt/cal" || path == "/mnt/cal/ctl" || path == "/mnt/cal/accounts")
		return 1;
	if(prefix(path, "/mnt/cal/accounts/") && componentcount(path) <= 4)
		return 1;
	# Any ctl (root, account, calendar) configures the server or creates
	# events; alerts is the reminder stream msg9p reads, not the agent's;
	# pending, approve and deny are the user's verdict on proposals.
	if(prefix(path, "/mnt/cal/"))
		return pathhascomponent(path, "ctl") ||
			path == "/mnt/cal/alerts" || prefix(path, "/mnt/cal/alerts/") ||
			path == "/mnt/cal/pending" || path == "/mnt/cal/approve" ||
			path == "/mnt/cal/deny";
	return 0;
}

fixedservicecontrolpath(path: string): int
{
	return path == "/mnt/matrix" || prefix(path, "/mnt/matrix/") ||
		path == "/mnt/wsys" || prefix(path, "/mnt/wsys/") ||
		path == "/mnt/git" || prefix(path, "/mnt/git/") ||
		path == "/n/git" || prefix(path, "/n/git/") ||
		path == "/mnt/vision" || prefix(path, "/mnt/vision/") ||
		path == "/mnt/gps" || prefix(path, "/mnt/gps/") ||
		path == "/mnt/speech" || prefix(path, "/mnt/speech/") ||
		path == "/mnt/web" || prefix(path, "/mnt/web/") ||
		path == "/n/web" || prefix(path, "/n/web/") ||
		path == "/mnt/wiki" || prefix(path, "/mnt/wiki/") ||
		path == "/mnt/wikia" || prefix(path, "/mnt/wikia/") ||
		path == "/n/wikia" || prefix(path, "/n/wikia/") ||
		path == "/mnt/keys" || prefix(path, "/mnt/keys/") ||
		path == "/mnt/keysrv" || prefix(path, "/mnt/keysrv/") ||
		path == "/mnt/registry" || prefix(path, "/mnt/registry/") ||
		path == "/mnt/video" || prefix(path, "/mnt/video/") ||
		path == "/phone" || prefix(path, "/phone/");
}

directmailsendpath(path: string): int
{
	if(path == "/mnt/mail" || path == "/mnt/mailro" || prefix(path, "/mnt/mailro/"))
		return 1;
	if(prefix(path, "/mnt/mail/")) {
		if(pathhascomponent(path, "compose") || pathhascomponent(path, "draft-reply"))
			return 1;
		if(mailaccountancestor(path))
			return 1;
	}
	return 0;
}

mailaccountancestor(path: string): int
{
	# /mnt/mail/accounts/<acct> exposes compose.
	if(prefix(path, "/mnt/mail/accounts/") && componentcount(path) <= 4)
		return 1;
	# /mnt/mail/accounts/<acct>/boxes/<box>/<uid> exposes draft-reply.
	if(prefix(path, "/mnt/mail/accounts/") && pathhascomponent(path, "boxes") &&
	   componentcount(path) <= 7)
		return 1;
	return 0;
}

prefix(s, p: string): int
{
	if(len s < len p)
		return 0;
	return s[0:len p] == p;
}

pathhascomponent(path, want: string): int
{
	i := 0;
	n := len path;
	while(i < n) {
		while(i < n && path[i] == '/')
			i++;
		j := i;
		while(j < n && path[j] != '/')
			j++;
		if(j > i && path[i:j] == want)
			return 1;
		i = j;
	}
	return 0;
}

componentcount(path: string): int
{
	nc := 0;
	i := 0;
	n := len path;
	while(i < n) {
		while(i < n && path[i] == '/')
			i++;
		if(i >= n)
			break;
		nc++;
		while(i < n && path[i] != '/')
			i++;
	}
	return nc;
}

directwritepath(path: string): int
{
	return path == "/mnt/msg/draft" || path == "/mnt/msg/flag";
}

# Stable 32-bit FNV-1a hash of a path, rendered as 8 hex digits.  The COW
# overlay for a granted writable path must be keyed by the path itself, not by
# where it happens to sit in a per-call list: exec stages a different (larger)
# writable set than the in-process tools, so a positional index put the same
# granted path on different overlays for exec vs write/list/read — a file
# written by one tool was then invisible to another (INFR-435).
overlaykey(path: string): string
{
	h := int 16r811c9dc5;
	b := array of byte path;
	for(i := 0; i < len b; i++) {
		h = h ^ int b[i];
		h = h * 16r01000193;
	}
	return sys->sprint("%8.8ux", h);
}

# An overlay is this session's or an earlier one's: activity ids start
# again at 1 when InferNode does, and /tmp persists, so a new task 1 given
# the folder an earlier task 1 had took over its overlay, with changes the
# user had not approved in it, to be shown as its own and promoted with
# its own.  The overlay notes when the emulator it was made in started
# (boot= in .cowmeta, which cowfs keeps from the agent); one from another
# start, with changes in it, is set aside, not deleted: they were never
# approved, nor refused.  Within one start, every tool server of the activity
# shares the overlay as before.
BOOTSLACK: con 2;	# seconds: the start time is worked out, not read

bootstamp(): int
{
	daytime := load Daytime Daytime->PATH;
	if(daytime == nil)
		return 0;
	return daytime->now() - sys->millisec() / 1000;
}

# Rewritten only when the stamp is not already there: every call of every
# tool of the activity stamps its overlay, at once, and a rewrite (create,
# then write) read in between by another call's setaside had no stamp.
markboot(overlaydir: string, boot: int)
{
	if(boot == 0)
		return;
	meta := "";
	(nil, lines) := sys->tokenize(readfile(overlaydir + "/.cowmeta"), "\n");
	for(; lines != nil; lines = tl lines){
		if(hd lines == "boot=" + string boot)
			return;
		if(!prefix(hd lines, "boot="))
			meta += hd lines + "\n";
	}
	fd := sys->create(overlaydir + "/.cowmeta", Sys->OWRITE, 8r644);
	if(fd == nil)
		return;
	sys->fprint(fd, "%sboot=%d\n", meta, boot);
}

setasidestale(overlaydir: string): string
{
	init();
	(kept, nil) := setaside(overlaydir, bootstamp());
	return kept;
}

# Returns where the overlay was kept ("" if it is this start's, or
# empty), and an error when one that had to be set aside could not be:
# it was then used, an earlier session's unapproved changes and all,
# and stamped as this start's.
setaside(overlaydir: string, boot: int): (string, string)
{
	(ok, nil) := sys->stat(overlaydir);
	if(ok < 0 || boot == 0)
		return ("", nil);
	was := 0;
	(nil, lines) := sys->tokenize(readfile(overlaydir + "/.cowmeta"), "\n");
	for(; lines != nil; lines = tl lines)
		if(prefix(hd lines, "boot="))
			was = int (hd lines)[len "boot=":];
	if(was != 0 && was - boot <= BOOTSLACK && boot - was <= BOOTSLACK)
		return ("", nil);
	# No stamp, in an overlay made since this start: another call of
	# this activity is making it, or rewriting its record, now.  An
	# earlier start's is older than this start (an unstamped one too:
	# made before stamps were), and is set aside as before.
	if(was == 0){
		(dok, dd) := sys->stat(overlaydir);
		if(dok >= 0 && dd.mtime + BOOTSLACK >= boot)
			return ("", nil);
	}
	# Nothing staged in it: nothing to keep.
	staged := 0;
	fd := sys->open(overlaydir, Sys->OREAD);
	if(fd != nil) {
		for(;;) {
			(n, d) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				if(d[i].name != ".cowmeta")
					staged = 1;
		}
		fd = nil;
	}
	if(!staged)
		return ("", nil);	# nothing in it to keep apart: used as it is
	# Kept beside the others, under a name no activity's overlay has.
	(nil, base) := splitlast(overlaydir);
	dir := sys->nulldir;
	dir.name = sys->sprint("kept-%d-%s", was, base);
	if(sys->wstat(overlaydir, dir) < 0) {
		e := sys->sprint("%s holds an earlier session's changes and cannot be set aside: %r", overlaydir);
		sys->fprint(sys->fildes(2), "nsconstruct: %s\n", e);
		return ("", e);
	}
	sys->fprint(sys->fildes(2), "nsconstruct: %s is from an earlier session: kept as %s, not used\n", overlaydir, dir.name);
	(parent, nil) := splitlast(overlaydir);
	return (parent + "/" + dir.name, nil);
}

splitlast(path: string): (string, string)
{
	for(i := len path - 1; i >= 0; i--)
		if(path[i] == '/')
			return (path[0:i], path[i+1:]);
	return ("", path);
}

overlaywritepaths(paths: list of string, actid: int): string
{
	cowfs: Cowfs;
	for(p := paths; p != nil; p = tl p) {
		fullpath := hd p;
		# Scratch already has a dedicated per-activity cowfs projection below.
		# Recursively staging that mount can block while its manifest is built.
		if(fullpath == "/tmp/veltro/scratch")
			continue;
		if(directwritepath(fullpath))
			continue;
		if(cowfs == nil) {
			cowfs = load Cowfs Cowfs->PATH;
			if(cowfs == nil)
				return sys->sprint("cannot load cowfs: %r");
		}
		(ok, nil) := sys->stat(fullpath);
		if(ok < 0)
			continue;
		# Keyed by (activity, path) so every tool that is granted the same
		# writable path shares one overlay and sees the same files.
		overlaydir := sys->sprint("/tmp/veltro/cow/%d-%s", actid, overlaykey(fullpath));
		boot := bootstamp();
		(nil, serr) := setaside(overlaydir, boot);
		if(serr != nil)
			return serr;
		merr := mkdirp(overlaydir);
		if(merr != nil)
			return sys->sprint("cowfs overlay %s: %s", overlaydir, merr);

		(mntfd, cerr) := cowfs->start(fullpath, overlaydir);
		if(cerr != nil)
			return sys->sprint("cowfs %s: %s", fullpath, cerr);
		markboot(overlaydir, boot);

		# MCREATE here is safe in a way it is NOT for the plain MREPL
		# binds above (which restrict MCREATE to /tmp): every mutation
		# through a cowfs mount — create, write/copy-up, remove/whiteout —
		# lands in the per-agent ephemeral overlay (overlaydir), never the
		# real base. These are exactly caps.writepaths (write already
		# granted), so creation of new files is intended; cowfs confines
		# it to the overlay and validates create names (safename) so it
		# cannot escape. Without MCREATE the granted overlay would be
		# silently create-only-via-modify, breaking legitimate new-file
		# writes the agent is entitled to.
		if(sys->mount(mntfd, nil, fullpath, Sys->MREPL|Sys->MCREATE, nil) < 0)
			return sys->sprint("cowfs mount %s: %r", fullpath);
	}
	return nil;
}

# The manifest's file, made in the name space the UI reads: called
# before restrictns, which may give the agent a /tmp of its own.
openmanifest(mpath: string): ref Sys->FD
{
	if(sys == nil)
		init();
	mkdirp("/tmp/veltro/.ns");
	return sys->create(mpath, Sys->OWRITE, FILE_MODE);
}

# Emit namespace manifest for the UI to display, on fd (openmanifest's),
# one entry per line:
#   path=/dev/time label=System Clock perm=ro
# Must be called AFTER restrictns() from the restricted namespace
# so stat checks reflect exactly what the agent can access.
emitmanifest(caps: ref Capabilities, fd: ref Sys->FD)
{
	if(sys == nil)
		init();
	if(fd == nil)
		return;

	# Infrastructure paths — always checked
	infra := array[] of {
		# (path, label, default-perm)
		("/dev/time",      "System Clock",     "ro"),
		("/dev/cons",      "Console",          "rw"),
		("/dev/null",      "Null Device",      "rw"),
		("/lib/certs",     "Certificates",     "ro"),
		("/lib/veltro",    "Veltro Config",    "ro"),
		("/dis/veltro",    "Veltro Tools",     "ro"),
		("/tmp/veltro/scratch", "Activity Scratch", "cow"),
	};

	for(i := 0; i < len infra; i++) {
		(path, label, perm) := infra[i];
		(ok, nil) := sys->stat(path);
		if(ok >= 0)
			sys->fprint(fd, "path=%s label=%s perm=%s\n", path, label, perm);
	}

	# /n entries — capability-driven (import yard)
	nentries := array[] of {
		("/phone",    "Phone Bridge",     "rw"),
		# The LLM (llm9p), UI surface (luciuisrv) and MCP providers live under
		# /mnt now — application mount points, schema is ours, not /n imports
		# (docs/NAMESPACE-LAYOUT.md).
		("/mnt/llm",  "LLM Service",      "rw"),
		("/mnt/ui",   "UI Service",       "rw"),
		("/mnt/mcp",  "MCP Providers",    "rw"),
		("/mnt/matrix", "Matrix Runtime", "rw"),
		("/mnt/wsys", "Window Pictures", "ro"),
		("/mnt/vision", "Vision Service", "rw"),
		("/mnt/gps", "GPS Receiver", "ro"),
		("/mnt/git", "Git", "rw"),
		("/mnt/web", "Web Service", "rw"),
		("/mnt/wiki", "Wiki Store", "rw"),
		("/mnt/wikia", "Wiki Agent", "rw"),
		("/mnt/speech", "Speech", "rw"),
		("/mnt/registry", "Registry", "rw"),
	};

	for(i = 0; i < len nentries; i++) {
		(path, label, perm) := nentries[i];
		(ok, nil) := sys->stat(path);
		if(ok >= 0)
			sys->fprint(fd, "path=%s label=%s perm=%s\n", path, label, perm);
	}

	# /n/local subpaths from caps.paths
	localpaths := filterpaths(caps.paths, "/n/local/");
	for(lp := localpaths; lp != nil; lp = tl lp) {
		fullpath := "/n/local/" + hd lp;
		(ok, nil) := sys->stat(fullpath);
		perm := grantperm(fullpath, caps);
		if(ok >= 0)
			sys->fprint(fd, "path=%s label=%s perm=%s\n", fullpath, hd lp, perm);
	}

	# Xenith-related entries
	if(caps.xenith) {
		xpaths := array[] of {
			("/chan",          "Xenith Windows",  "rw"),
		};
		for(i = 0; i < len xpaths; i++) {
			(path, label, perm) := xpaths[i];
			(ok, nil) := sys->stat(path);
			if(ok >= 0)
				sys->fprint(fd, "path=%s label=%s perm=%s\n", path, label, perm);
		}
	}

	# Extra dirs from caps.paths (e.g. /dis/wm, /appl/veltro).
	# These are explicitly granted namespace paths — they MUST appear
	# in the manifest so the Resource view reflects the actual namespace.
	# Skip paths already handled above.
	emitted: list of string;
	for(ii := 0; ii < len infra; ii++) {
		(ip, nil, nil) := infra[ii];
		emitted = ip :: emitted;
	}
	for(ii = 0; ii < len nentries; ii++) {
		(np, nil, nil) := nentries[ii];
		emitted = np :: emitted;
	}
	for(ep := caps.paths; ep != nil; ep = tl ep) {
		p := hd ep;
		if(len p < 2 || p[0] != '/')
			continue;
		# Skip /n/local subpaths (handled above with cow logic)
		if(len p > 9 && p[0:9] == "/n/local/")
			continue;
		if(inlist(p, emitted))
			continue;
		(ok, nil) := sys->stat(p);
		perm := grantperm(p, caps);
		if(directwritepath(p) && inlist(p, caps.writepaths))
			perm = "rw";
		if(caps.actid < 0)
			perm = "ro";
		if(ok >= 0)
			sys->fprint(fd, "path=%s label=%s perm=%s\n", p, p[1:], perm);
	}

	fd = nil;
}

# Verify namespace matches expected security policy
# Checks both positive (expected paths accessible) and negative
# (dangerous paths inaccessible) assertions.
verifyns(expected: list of string): string
{
	if(sys == nil)
		init();

	# Note: We do NOT grep /prog/$pid/ns (the mount table) for path
	# strings like "/n/local" or "#U". After bind-replace, the mount
	# table retains historical entries masked by later MREPL binds.
	# For example, "bind '#U*' /n/local" persists even though
	# restrictdir("/n", ...) hides /n/local. The stat() checks below
	# are the only reliable accessibility test after bind-replace.

	# Negative assertions: verify dangerous paths are NOT accessible
	dangerous := array[] of {
		"/n/local",
		"/.env",
		"/.git",
		"/CLAUDE.md",
		"/tool/ctl",
		"/tool/ns",
		"/tool/event",
		"/tool/view",
		"/mnt/toolctl",
		"/mnt/toolctl/ctl",
		"/mnt/msg/ctl",
		"/mnt/msg/pending",
		"/mnt/msg/approve",
		"/mnt/msg/deny",
		"/mnt/cal/pending",
		"/mnt/cal/approve",
		"/mnt/cal/deny",
		"/mnt/wallet/ctl",
		"/mnt/wallet/pending",
		"/mnt/wallet/new",
		"/n/wallet/ctl",
		"/n/wallet/pending",
		"/n/wallet/new",
	};
	for(i := 0; i < len dangerous; i++) {
		(dok, nil) := sys->stat(dangerous[i]);
		if(dok >= 0)
			return sys->sprint("violation: %s still accessible", dangerous[i]);
	}

	# Positive assertions: verify expected paths are accessible
	for(e := expected; e != nil; e = tl e) {
		path := hd e;
		(ok, nil) := sys->stat(path);
		if(ok < 0)
			return sys->sprint("expected path missing: %s", path);
	}

	return nil;
}

# Emit audit log of namespace restriction operations
emitauditlog(id: string, ops: list of string)
{
	# -1: a direct caller outside restrictns has no activity to attribute the
	# restriction to. The field is still emitted so a reader can tell an
	# unattributed record from one written before attribution existed.
	emitauditlogto(id, -1, ops, nil, 1, nil);
}

# The manifests of one emulator are numbered, so that a later process
# with an earlier one's pid does not write over the file a sealed record
# names.
manifestseq := 0;

emitauditlogto(id: string, actid: int, ops: list of string, auditfd: ref Sys->FD,
	allowfallback: int, nsfd: ref Sys->FD): int
{
	if(sys == nil)
		init();

	mkdirp(AUDIT_DIR);

	content := sys->sprint("# Veltro Namespace Audit (v3)\n# ID: %s\n\n", id);

	# Operations arrive newest-first; render oldest-first
	revops: list of string;
	for(; ops != nil; ops = tl ops)
		revops = hd ops :: revops;
	for(; revops != nil; revops = tl revops)
		content += (hd revops) + "\n";

	# Dump current namespace state: through the file the caller opened
	# while /prog still held it, or by name.
	nscontent: string;
	if(nsfd != nil)
		nscontent = readfd(nsfd);
	else
		nscontent = readfile(sys->sprint("/prog/%d/ns", sys->pctl(0, nil)));
	if(nscontent != "")
		content += "\n# Current namespace:\n" + nscontent;

	# A sealed record's manifest keeps its name: the file is the pid's
	# first (id.ns, as before) or, that taken, the next free of id.N.ns.
	mname := id;
	auditpath := AUDIT_DIR + "/" + mname + ".ns";
	if(auditfd != nil)
		for(try := 0; try < 64 && sys->stat(auditpath).t0 >= 0; try++) {
			mname = sys->sprint("%s.%d", id, ++manifestseq);
			auditpath = AUDIT_DIR + "/" + mname + ".ns";
		}
	fd := sys->create(auditpath, Sys->OWRITE, FILE_MODE);
	if(fd != nil) {
		b := array of byte content;
		sys->write(fd, b, len b);
		fd = nil;
	}

	# Provenance (INFR-355): seal the manifest hash into the audit chain.
	# The full manifest stays in AUDIT_DIR; the chain pins it so it cannot
	# be quietly edited after the fact. restrictns passes a pre-opened append
	# FD because /mnt/audit is deliberately absent from the completed namespace;
	# direct callers fall back to Audit->log and may no-op when auditing is off.
	# restrictns must not use that fallback: /mnt has already been narrowed, and
	# opening a hidden or stale 9P audit mount can block namespace construction.
	if(allowfallback && audit == nil) {
		a := load Audit Audit->PATH;
		if(a != nil) {
			a->init();
			audit = a;
		}
	}
	if(kr == nil)
		kr = load Keyring Keyring->PATH;
	if(kr != nil) {
		mb := array of byte content;
		digest := array[Keyring->SHA256dlen] of byte;
		kr->sha256(mb, len mb, digest, nil);
		hex := "";
		for(i := 0; i < len digest; i++)
			hex += sys->sprint("%.2ux", int digest[i]);
		# id names the emitting process; it is not an activity id, so on its
		# own it cannot tie a restriction to the agent it restricted
		# (INFR-409). Carry the activity explicitly.
		msg := sys->sprint("id=%s activity=%d manifest=%s.ns sha256=%s size=%d",
			id, actid, mname, hex, len mb);
		if(auditfd != nil) {
			line := array of byte ("veltro nsrestrict " + msg + "\n");
			if(sys->write(auditfd, line, len line) != len line)
				return -1;
			return 0;
		}
		if(allowfallback && audit != nil)
			return audit->log("veltro", "nsrestrict", msg);
	}
	return -1;
}

# Helper: create directory with parents
mkdirp(path: string): string
{
	if(sys == nil)
		init();

	# Check if already exists
	(ok, nil) := sys->stat(path);
	if(ok >= 0)
		return nil;

	# Create parent directories first
	err := mkparent(path);
	if(err != nil)
		return err;

	fd := sys->create(path, Sys->OREAD, DIR_MODE);
	if(fd == nil) {
		# TOCTOU race: a concurrent restrictns (e.g. a tool-call asyncexec
		# overlapping a child tools9p's emitmanifest, both spawned by
		# back-to-back `task` calls) may have created this shared ancestor
		# between our stat() above and this create(). Directory creation is
		# idempotent: if it now exists as a directory, that is success.
		# Without this, the loser of the race returned "cannot create … file
		# exists", which surfaced to the agent as "namespace restriction
		# failed" and dropped a delegated task (more likely with models that
		# batch multiple task tool-calls in one turn).
		(ok2, d2) := sys->stat(path);
		if(ok2 >= 0 && (d2.mode & Sys->DMDIR))
			return nil;
		return sys->sprint("cannot create %s: %r", path);
	}
	fd = nil;
	return nil;
}

# Helper: create parent directory
mkparent(path: string): string
{
	parent := "";
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			parent = path[0:i];
			break;
		}
	}

	if(parent == "" || parent == "/")
		return nil;

	return mkdirp(parent);
}

# Helper: read file contents
readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	return readfd(fd);
}

readfd(fd: ref Sys->FD): string
{
	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	return result;
}

# The shadow directories this instance of the module has made.
shadows(): list of string
{
	return madeshadows;
}

# Clean up shadow directories for the current process
cleanup()
{
	if(sys == nil)
		init();

	pid := sys->pctl(0, nil);
	prefix := sys->sprint("%d-", pid);

	fd := sys->open(SHADOW_BASE, Sys->OREAD);
	if(fd == nil)
		return;

	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			name := dirs[i].name;
			if(len name >= len prefix && name[0:len prefix] == prefix)
				rmshadow(SHADOW_BASE + "/" + name);
		}
	}
}

# Remove one shadow: its placeholders, then itself.  In the name space
# that made it each placeholder has the real file or directory bound on
# it, and removing by name through that bind removed the real thing (a
# granted directory's files, then the directory).  What is bound there is
# taken off first; a placeholder is an empty file or directory, and
# nothing below one is touched.
rmshadow(path: string)
{
	names: list of string;
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil) {
		for(;;) {
			(n, dirs) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				names = dirs[i].name :: names;
		}
		fd = nil;
	}
	for(; names != nil; names = tl names) {
		child := path + "/" + hd names;
		while(sys->unmount(nil, child) >= 0)
			;
		sys->remove(child);
	}
	sys->remove(path);
}
