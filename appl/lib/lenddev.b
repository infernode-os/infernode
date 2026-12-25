implement Lenddev;

#
# What cpu(1) and rcmd(1) export when no tree is named (#1356).  They
# exported /dev as it stood, and with it the viewer's whole screen, the
# keys typed to its other programs, its snarf buffer, its host's
# terminal and /dev/sysctl: a node could copy the screen and halt the
# machine.  The files lent are named here, so that a device added to /dev
# is not lent by being there.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "memfs.m";
include "lenddev.m";

# the console, whoever serves it: a window's, in a window
Console: con "cons consctl null";

# Lent to be read: they can be written here, by their owner, as whom the
# export serves (the time of day, the machine's name).
Readonly: con "time msec user hostowner sysname random notquiterandom";

# A screen of the session's own.
Display: con "draw pointer cursor keyboard keyboards fingers wmsize";

# The tree is in a file system in memory, the session's alone: what the
# far end makes beside the devices is there, not on this machine's disk.
Treesize: con 64*1024;
Tree: con "/tmp";	# covered in the session's name space alone

mkroot(): (string, string)
{
	sys = load Sys Sys->PATH;
	memfs := load MemFS MemFS->PATH;
	if(memfs == nil)
		return (nil, sys->sprint("cannot load %s: %r", MemFS->PATH));
	if((e := memfs->init()) != nil)
		return (nil, e);
	fd := memfs->newfs(Treesize);
	if(fd == nil)
		return (nil, sys->sprint("memfs: %r"));
	if(sys->mount(fd, nil, Tree, Sys->MREPL|Sys->MCREATE, nil) < 0)
		return (nil, sys->sprint("mount memfs on %s: %r", Tree));
	fd = nil;
	root := Tree + "/lent";
	dev := root + "/dev";
	ro := Tree + "/ro";
	lent := Tree + "/rolent";
	for(l := root :: dev :: ro :: lent :: nil; l != nil; l = tl l)
		if(sys->create(hd l, Sys->OREAD, Sys->DMDIR|8r700) == nil)
			return (nil, sys->sprint("cannot make %s: %r", hd l));
	if((e = put("/dev", Console, dev)) != nil
	|| (e = put("/dev", Readonly, ro)) != nil
	|| (e = lend(ro, lent)) != nil
	|| (e = put(lent, Readonly, dev)) != nil)
		return (nil, e);
	if(ownscreen() && (e = put("/dev", Display, dev)) != nil)
		return (nil, e);
	return (root, nil);
}

#
# Whether the display has nothing else on it: no client of the draw
# device, which is every program drawing on it, a window manager among
# them, in this name space or not.
#
ownscreen(): int
{
	fd := sys->open("/dev/draw", Sys->OREAD);
	if(fd == nil)
		return 0;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n < 0)
			return 0;
		if(n == 0)
			return 1;
		for(i := 0; i < n; i++)
			if(d[i].name != "new")
				return 0;
	}
}

# the files of from that are there, bound in to
put(from, names, dir: string): string
{
	for((nil, l) := sys->tokenize(names, " "); l != nil; l = tl l){
		f := from + "/" + hd l;
		at := dir + "/" + hd l;
		(ok, d) := sys->stat(f);
		if(ok < 0)
			continue;
		mode := 8r600;
		if(d.mode & Sys->DMDIR)
			mode = Sys->DMDIR|8r700;
		if(sys->create(at, Sys->OREAD, mode) == nil)
			return sys->sprint("cannot make %s: %r", at);
		if(sys->bind(f, at, Sys->MREPL) < 0)
			return sys->sprint("cannot lend %s: %r", f);
	}
	return nil;
}

#
# A tree to be read is a read-only export of it, mounted: the export
# refuses every change.  It is made in a copy of the name space taken
# before the mount, and ends when the mount goes.
#
lend(src, at: string): string
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return sys->sprint("cannot make a pipe: %r");
	done := chan of string;
	spawn lender(src, p[0], done);
	p[0] = nil;
	if((e := <-done) != nil)
		return e;
	if(sys->mount(p[1], nil, at, Sys->MREPL, nil) < 0)
		return sys->sprint("mount %s: %r", at);
	return nil;
}

lender(src: string, fd: ref Sys->FD, done: chan of string)
{
	e: string;
	if(sys->pctl(Sys->FORKNS, nil) < 0
	|| sys->export(fd, src, Sys->EXPASYNC|Sys->EXPREADONLY) < 0)
		e = sys->sprint("cannot lend %s to be read: %r", src);
	fd = nil;
	done <-= e;
}
