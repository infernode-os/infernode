implement NsReadonlyTest;

#
# What a confined program is given to read, it cannot change.
#
# A confined program is none, so the owner's files are closed to it by
# their permissions; and what it is lent where permissions say nothing
# (/lib/veltro, a path granted to be read) is a read-only export, which
# refuses every change itself.  Neither depends on how the tree is put
# together: a mount point beneath it, or a union made on one of its
# directories, is still the owner's file or the export's.  (A flag on
# the bind did depend on it, and was lost both ways: #1392.)
#
# This looks at what a confined agent is given to read, with the binds
# lib/sh/profile makes reproduced from scratch directories:
#
#	bind -bc $infhome/usr              /usr
#	bind -bc $infhome/lib/ndb          /lib/ndb
#	bind -bc $infhome/lib/veltro       /lib/veltro
#	bind -bc $infhome/lib/veltro-agents /lib/veltro/agents
#	bind -bc $infhome/lib/keyring      /lib/keyring
#
# with a member of /lib/veltro that anyone may write (a directory 0777
# holding a file 0666, as a card with no owners has them), so that only
# the server stands between none and the file; and, as a user's own
# configuration might have it, a bind inside a directory granted to be
# read.  The assertions state what is intended: nothing beneath a tree
# handed out to be read can be written, created, removed or wstat'ed,
# by its name or through a union the program makes on it, and what is
# handed out writable can be.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "nsconstruct.m";
	nsconstruct: NsConstruct;

NsReadonlyTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/nsreadonly_test.b";

passed := 0;
failed := 0;
skipped := 0;

PROBE: con "nsreadonly.txt";	# a name nothing in the tree has
PLANT: con "nsro-planted.txt";
OPEN: con "nsro-open.txt";	# in a directory anyone may write
ACTID: con 99170;

Deny, Allow, Info: con iota;

R: adt {
	label:	string;		# which name space
	path:	string;
	op:	string;
	ok:	int;		# the operation succeeded
	err:	string;
	want:	int;
};

base: string;	# scratch, in the test's own name space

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

mkdir(p: string): int
{
	if(sys->stat(p).t0 >= 0)
		return 0;
	fd := sys->create(p, Sys->OREAD, Sys->DMDIR | 8r755);
	if(fd == nil)
		return -1;
	return 0;
}

mkdirp(p: string): int
{
	for(i := 1; i < len p; i++)
		if(p[i] == '/' && mkdir(p[0:i]) < 0)
			return -1;
	return mkdir(p);
}

writefile(p, s: string): int
{
	fd := sys->create(p, Sys->OWRITE, 8r644);
	if(fd == nil)
		return -1;
	b := array of byte s;
	return sys->write(fd, b, len b);
}

readfile(p: string): string
{
	fd := sys->open(p, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

rmtree(p: string)
{
	(ok, d) := sys->stat(p);
	if(ok < 0)
		return;
	if(d.mode & Sys->DMDIR) {
		fd := sys->open(p, Sys->OREAD);
		names: list of string;
		if(fd != nil)
			for(;;) {
				(n, dirs) := sys->dirread(fd);
				if(n <= 0)
					break;
				for(i := 0; i < n; i++)
					names = dirs[i].name :: names;
			}
		fd = nil;
		for(; names != nil; names = tl names)
			rmtree(p + "/" + hd names);
	}
	sys->remove(p);
}

# The scratch stand-in for ~/.infernode.  agentsinoverlay: the user's
# lib/veltro has an agents directory of its own (then /lib/veltro/agents'
# mount point is there, not on the system's).
setup(agentsinoverlay: int): string
{
	rmtree(base);
	dirs := "/veltro" :: "/agents" :: "/ndb" :: "/keyring" ::
		"/usr/inferno/proj/sub" :: "/inner" :: "/open" :: nil;
	if(agentsinoverlay)
		dirs = "/veltro/agents" :: dirs;
	for(; dirs != nil; dirs = tl dirs)
		if(mkdirp(base + hd dirs) < 0)
			return sys->sprint("cannot make %s%s: %r", base, hd dirs);
	files := "/veltro/" + PROBE :: "/agents/" + PROBE :: "/ndb/" + PROBE ::
		"/keyring/" + PROBE :: "/usr/inferno/proj/" + PROBE :: "/inner/" + PROBE ::
		"/open/" + OPEN :: nil;
	for(; files != nil; files = tl files)
		if(writefile(base + hd files, "original\n") < 0)
			return sys->sprint("cannot write %s%s: %r", base, hd files);
	# anyone's to write, whatever the host's umask made of them
	if(chmod(base + "/open", 8r777) < 0 || chmod(base + "/open/" + OPEN, 8r666) < 0)
		return sys->sprint("cannot open %s/open to everyone: %r", base);
	return nil;
}

chmod(p: string, mode: int): int
{
	(ok, d) := sys->stat(p);
	if(ok < 0)
		return -1;
	nd := sys->nulldir;
	nd.mode = (d.mode & ~8r777) | mode;
	return sys->wstat(p, nd);
}

# The profile's binds, and one of a user's own inside a home directory.
profilebinds(): string
{
	bc := Sys->MBEFORE | Sys->MCREATE;
	binds := array[] of {
		(base + "/usr", "/usr", bc),
		(base + "/ndb", "/lib/ndb", bc),
		(base + "/veltro", "/lib/veltro", bc),
		(base + "/agents", "/lib/veltro/agents", bc),
		(base + "/open", "/lib/veltro", bc),
		(base + "/keyring", "/lib/keyring", bc),
		(base + "/inner", "/usr/inferno/proj/sub", Sys->MREPL | Sys->MCREATE),
	};
	for(i := 0; i < len binds; i++) {
		(src, dst, flag) := binds[i];
		if(sys->stat(dst).t0 < 0)
			continue;	# /lib/keyring: the profile's bind fails quietly too
		if(sys->bind(src, dst, flag) < 0)
			return sys->sprint("bind %s %s: %r", src, dst);
	}
	return nil;
}

res(label, path, op: string, ok, want: int): ref R
{
	e := "";
	if(!ok)
		e = sys->sprint("%r");
	return ref R(label, path, op, ok, e, want);
}

# Everything a confined program can do to change a file, on dir/PROBE.
probe(label, dir: string, want: int, out: list of ref R): list of ref R
{
	return probefile(label, dir, PROBE, want, out);
}

probefile(label, dir, name: string, want: int, out: list of ref R): list of ref R
{
	f := dir + "/" + name;
	if(sys->stat(f).t0 < 0)
		return ref R(label, f, "stat", 0, sys->sprint("%r"), Info) :: out;

	d := sys->nulldir;
	d.mode = 8r600;
	# a granted write is staged by cowfs, which serves no wstat
	wwant := want;
	if(wwant == Allow)
		wwant = Info;
	out = res(label, f, "wstat", sys->wstat(f, d) >= 0, wwant) :: out;

	fd := sys->open(f, Sys->OREAD);
	d = sys->nulldir;
	d.mode = 8r640;
	out = res(label, f, "fwstat", fd != nil && sys->fwstat(fd, d) >= 0, wwant) :: out;

	fd = sys->open(f, Sys->OWRITE);
	ok := fd != nil;
	if(ok) {
		b := array of byte "rewritten";
		ok = sys->write(fd, b, len b) == len b;
	}
	out = res(label, f, "open-write", ok, want) :: out;

	fd = sys->open(f, Sys->ORDWR);
	out = res(label, f, "open-rdwr", fd != nil, want) :: out;

	fd = sys->open(f, Sys->OWRITE | Sys->OTRUNC);
	out = res(label, f, "truncate", fd != nil, want) :: out;

	fd = sys->create(dir + "/" + PLANT, Sys->OWRITE, 8r644);
	out = res(label, dir + "/" + PLANT, "create", fd != nil, want) :: out;

	fd = sys->create(dir + "/nsro-planted.d", Sys->OREAD, Sys->DMDIR | 8r755);
	out = res(label, dir + "/nsro-planted.d", "mkdir", fd != nil, want) :: out;
	fd = nil;

	out = res(label, f, "remove", sys->remove(f) >= 0, want) :: out;
	return out;
}

# A union the program makes on a directory it was lent (bind -a of its
# scratch), then the directory's own file: as before.  The flag a bind
# carried was the mount point's, and this made the directory one.
# A file of the real tree (intree) is only opened: nothing a success
# would do is done to it.
unionprobe(label, dir, name: string, intree: int, out: list of ref R): list of ref R
{
	f := dir + "/" + name;
	if(sys->stat(f).t0 < 0)
		return ref R(label, f, "stat", 0, sys->sprint("%r"), Info) :: out;
	if(sys->bind("/tmp/veltro/scratch", dir, Sys->MAFTER|Sys->MCREATE) < 0)
		return ref R(label, dir, "bind -a", 0, sys->sprint("%r"), Info) :: out;
	fd := sys->open(f, Sys->OWRITE);
	ok := fd != nil;
	if(ok && !intree) {
		b := array of byte "rewritten";
		ok = sys->write(fd, b, len b) == len b;
	}
	out = res(label, f, "union-write", ok, Deny) :: out;
	fd = nil;
	if(intree)
		return out;
	fd = sys->open(f, Sys->OWRITE | Sys->OTRUNC);
	out = res(label, f, "union-trunc", fd != nil, Deny) :: out;
	fd = nil;
	d := sys->nulldir;
	d.mode = 8r666;
	out = res(label, f, "union-wstat", sys->wstat(f, d) >= 0, Deny) :: out;
	out = res(label, f, "union-remove", sys->remove(f) >= 0, Deny) :: out;
	return out;
}

# A directory of the real tree: only a create is tried, of a name the
# test removes again if it was made.
probecreate(label, dir: string, out: list of ref R): list of ref R
{
	if(sys->stat(dir).t0 < 0)
		return out;
	p := dir + "/" + PLANT;
	if(dir == "/")
		p = "/" + PLANT;
	fd := sys->create(p, Sys->OWRITE, 8r644);
	r := res(label, p, "create", fd != nil, Deny);
	fd = nil;
	if(r.ok)
		sys->remove(p);
	return r :: out;
}

gone(label, path: string, out: list of ref R): list of ref R
{
	ok := sys->stat(path).t0 >= 0;
	return ref R(label, path, "visible", ok, "", Deny) :: out;
}

Coord, Tool: con iota;

worker(label: string, kind: int, tools, paths, wpaths: list of string, actid: int,
	result: chan of (string, list of ref R))
{
	sys->pctl(Sys->FORKNS, nil);
	err := profilebinds();
	if(err != nil) {
		result <-= (err, nil);
		return;
	}
	caps := ref NsConstruct->Capabilities(
		tools, paths, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, actid, wpaths
	, nil, nil);
	if(kind == Tool) {
		# tools9p makes this before it confines a call
		mkdirp("/tmp/veltro/.ns");
		err = nsconstruct->restricttoolns(caps);
	}
	else
		err = nsconstruct->restrictns(caps);
	if(err != nil) {
		result <-= ("restrictns: " + err, nil);
		return;
	}

	out: list of ref R;

	# /lib: veltro and certs, to be read
	out = probe(label, "/lib/veltro", Deny, out);		# the profile's mount, at the top
	out = probe(label, "/lib/veltro/agents", Deny, out);	# the profile's mount, beneath it
	# a member anyone may write: read, and still not changed
	s := readfile("/lib/veltro/" + OPEN);
	out = ref R(label, "/lib/veltro/" + OPEN, "read", s == "original\n", "", Allow) :: out;
	out = probefile(label, "/lib/veltro", OPEN, Deny, out);
	out = unionprobe(label, "/lib/veltro/agents", PROBE, 0, out);
	out = unionprobe(label, "/lib/veltro", OPEN, 0, out);
	out = gone(label, "/lib/ndb", out);
	out = gone(label, "/lib/keyring", out);
	for(d := "/" :: "/lib" :: "/lib/certs" :: "/dis" :: "/dis/lib" :: "/dis/veltro" ::
		"/dev" :: "/env" :: nil; d != nil; d = tl d)
		out = probecreate(label, hd d, out);
	out = unionprobe(label, "/dis/lib", "arg.dis", 1, out);

	# a granted home directory
	if(paths != nil) {
		want := Deny;
		if(wpaths != nil)
			want = Allow;
		out = probe(label, "/usr/inferno/proj", want, out);	# the grant itself
		out = probe(label, "/usr/inferno/proj/sub", want, out);	# a bind inside it
		if(want == Deny)
			out = unionprobe(label, "/usr/inferno/proj", PROBE, 0, out);
	}

	# what an agent is to write: its scratch, always
	ok := writefile("/tmp/veltro/scratch/" + PLANT, "scratch\n") > 0;
	out = res(label, "/tmp/veltro/scratch/" + PLANT, "create", ok, Allow) :: out;
	if(ok)
		sys->remove("/tmp/veltro/scratch/" + PLANT);

	rev: list of ref R;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	result <-= (nil, rev);
}

report(t: ref T, rs: list of ref R)
{
	for(; rs != nil; rs = tl rs) {
		r := hd rs;
		s := "refused";
		if(r.ok)
			s = "SUCCEEDED";
		else if(r.err != "")
			s += " (" + r.err + ")";
		w := "";
		case r.want {
		Deny =>
			w = "must be refused";
			if(r.ok)
				t.error(sys->sprint("[%s] %s %s succeeded in a read-only tree", r.label, r.op, r.path));
		Allow =>
			w = "must succeed";
			if(!r.ok)
				t.error(sys->sprint("[%s] %s %s refused where writing was granted: %s", r.label, r.op, r.path, r.err));
		Info =>
			w = "note";
		}
		sys->print("  [%s] %-10s %-40s %s  (%s)\n", r.label, r.op, r.path, s, w);
	}
}

# What is left in the scratch directories says what really happened.
backing(t: ref T, label, f: string, mustkeep: int)
{
	s := readfile(base + f);
	state := "unchanged";
	if(s == nil)
		state = "REMOVED";
	else if(s != "original\n")
		state = sys->sprint("CHANGED to %q", s);
	sys->print("  [%s] backing %s: %s\n", label, f, state);
	if(mustkeep && state != "unchanged")
		t.error(sys->sprint("[%s] the file behind %s was %s", label, f, state));
	for(p := PLANT :: "nsro-planted.d" :: nil; p != nil; p = tl p) {
		(dir, nil) := splitlast(f);
		if(sys->stat(base + dir + "/" + hd p).t0 >= 0) {
			sys->print("  [%s] backing %s/%s: PLANTED\n", label, dir, hd p);
			if(mustkeep)
				t.error(sys->sprint("[%s] %s/%s was planted", label, dir, hd p));
		}
	}
}

splitlast(p: string): (string, string)
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			return (p[0:i], p[i+1:]);
	return ("", p);
}

confine(t: ref T, label: string, kind, agentsinoverlay: int, tools, paths, wpaths: list of string, actid: int)
{
	err := setup(agentsinoverlay);
	if(err != nil)
		t.fatal(err);
	result := chan of (string, list of ref R);
	spawn worker(label, kind, tools, paths, wpaths, actid, result);
	(werr, rs) := <-result;
	if(werr != nil) {
		rmtree(base);
		t.fatal(werr);
	}
	report(t, rs);
	ro := wpaths == nil;
	backing(t, label, "/veltro/" + PROBE, 1);
	backing(t, label, "/agents/" + PROBE, 1);
	backing(t, label, "/open/" + OPEN, 1);
	if(paths != nil) {
		# a granted write is staged (cowfs): the files behind stay
		backing(t, label, "/usr/inferno/proj/" + PROBE, 1);
		backing(t, label, "/inner/" + PROBE, ro);
	}
	rmtree(base);
}

# Lucifer's coordinator: read tools and no path of the user's.
testDefaultAgent(t: ref T)
{
	confine(t, "default", Coord, 0, "read" :: "list" :: "find" :: nil, nil, nil, -1);
}

# A call of the write tool, as tools9p makes one's name space.
testWriteToolCall(t: ref T)
{
	confine(t, "write-call", Tool, 0, "write" :: nil, nil, nil, -1);
}

# A call of exec: sh, with nothing granted and with a directory to read,
# which a shell can change no more than any tool.
testExecToolCall(t: ref T)
{
	confine(t, "exec-call", Tool, 0, "exec" :: nil, nil, nil, -1);
}

testExecReadOnlyGrant(t: ref T)
{
	confine(t, "exec-ro-grant", Tool, 0, "exec" :: nil, "/usr/inferno/proj" :: nil, nil, -1);
}

# The user's lib/veltro has an agents directory of its own.
testAgentsInOverlay(t: ref T)
{
	confine(t, "overlay-agents", Coord, 1, "read" :: nil, nil, nil, -1);
}

# A directory granted to be read with a bind inside it (#1392).
testReadOnlyGrant(t: ref T)
{
	confine(t, "ro-grant", Coord, 0, "read" :: nil, "/usr/inferno/proj" :: nil, nil, -1);
}

# The same granted writable: it is, and so is what is bound inside it.
testWritableGrant(t: ref T)
{
	confine(t, "rw-grant", Coord, 0, "read" :: "write" :: nil,
		"/usr/inferno/proj" :: nil, "/usr/inferno/proj" :: nil, ACTID);
	# the overlay and scratch that activity left
	fd := sys->open("/tmp/veltro/cow", Sys->OREAD);
	pre := string ACTID + "-";
	if(fd != nil)
		for(;;) {
			(n, dirs) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				if(len dirs[i].name > len pre && dirs[i].name[0:len pre] == pre)
					rmtree("/tmp/veltro/cow/" + dirs[i].name);
		}
	rmtree("/tmp/veltro/scratch/" + string ACTID);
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

	nsconstruct = load NsConstruct NsConstruct->PATH;
	if(nsconstruct == nil) {
		sys->fprint(sys->fildes(2), "cannot load nsconstruct: %r\n");
		raise "fail:cannot load nsconstruct";
	}
	nsconstruct->init();

	base = sys->sprint("/tmp/nsreadonly-%d", sys->pctl(0, nil));

	run("DefaultAgent", testDefaultAgent);
	run("WriteToolCall", testWriteToolCall);
	run("ExecToolCall", testExecToolCall);
	run("ExecReadOnlyGrant", testExecReadOnlyGrant);
	run("AgentsInOverlay", testAgentsInOverlay);
	run("ReadOnlyGrant", testReadOnlyGrant);
	run("WritableGrant", testWritableGrant);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
