implement DossrvTest;

#
# dossrv(4) through a mount, where a shell cannot reach: a length set by
# wstat, a write past a file's end, a name's case, a file removed or cut
# short while another has it open, remove on close.  The volume is a small
# FAT12 made here.  (cmdfuzz's kinds dos and dosbad do the rest.)
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
	sh: Sh;
include "testing.m";
	testing: Testing;
	T: import testing;

DossrvTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/dossrv_test.b";

IMG: con "/tmp/dossrv_test.img";
MNT: con "/tmp/dossrv_test";
Clusters: con 40;
Data: con 1+1+4;	# boot, a FAT, a root of 64 entries

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" or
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

# a fresh volume, its free clusters full of x's
volume(t: ref T)
{
	sys->unmount(nil, MNT);
	b := array[(Data+Clusters)*512] of {* => byte 0};
	b[0:] = array[] of {byte 16reb, byte 16r58, byte 16r90};
	b[12] = byte 2;		# 512
	b[13] = byte 1;		# sectors to a cluster
	b[14] = byte 1;		# reserved
	b[16] = byte 1;		# FATs
	b[17] = byte 64;	# root entries
	b[19] = byte (Data+Clusters);
	b[21] = byte 16rf8;
	b[22] = byte 1;		# sectors to a FAT
	b[510:] = array[] of {byte 16r55, byte 16raa};
	b[512:] = array[] of {byte 16rf8, byte 16rff, byte 16rff};
	for(i := Data*512; i < len b; i++)
		b[i] = byte 'x';
	fd := sys->create(IMG, Sys->OWRITE, 8r666);
	if(fd == nil || sys->write(fd, b, len b) != len b)
		t.fatal(sys->sprint("cannot make %s: %r", IMG));
	fd = nil;
	if((e := sh->system(nil, "dossrv -f "+IMG+" -m "+MNT)) != nil)
		t.fatal("dossrv: "+e);
}

# how many clusters the volume has in use, as its FAT says
used(t: ref T): int
{
	fd := sys->open(IMG, Sys->OREAD);
	b := array[1024] of byte;
	if(fd == nil || sys->readn(fd, b, len b) != len b)
		t.fatal(sys->sprint("cannot read %s: %r", IMG));
	n := 0;
	for(c := 2; c < Clusters+2; c++){
		o := 512 + c*3/2;
		v := int b[o] | int b[o+1]<<8;
		if(c & 1)
			v >>= 4;
		if(v & 16rfff)
			n++;
	}
	return n;
}

put(t: ref T, name, s: string): ref Sys->FD
{
	fd := sys->create(MNT+"/"+name, Sys->ORDWR, 8r666);
	b := array of byte s;
	if(fd == nil || sys->write(fd, b, len b) != len b)
		t.fatal(sys->sprint("cannot write %s: %r", name));
	return fd;
}

get(name: string): string
{
	fd := sys->open(MNT+"/"+name, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("%r");
	b := array[8192] of byte;
	n := sys->readn(fd, b, len b);
	if(n < 0)
		return sys->sprint("%r");
	return string b[0:n];
}

rep(c: string, n: int): string
{
	s := "";
	while(n-- > 0)
		s += c;
	return s;
}

setlen(name: string, n: big): int
{
	d := sys->nulldir;
	d.length = n;
	return sys->wstat(MNT+"/"+name, d);
}

testLength(t: ref T)
{
	volume(t);
	put(t, "f", rep("a", 1500));
	t.asserteq(used(t), 3, "clusters of 1500 bytes");
	t.asserteq(setlen("f", big 600), 0, "cut to 600");
	t.assert(get("f") == rep("a", 600), "the first 600 bytes are left");
	t.asserteq(used(t), 2, "the clusters past the end are free");
	t.asserteq(setlen("f", big 1100), 0, "made 1100");
	t.assert(get("f") == rep("a", 600)+rep("\0", 500), "what it grew by is zeros");
	t.asserteq(setlen("f", big 0), 0, "cut to nothing");
	t.assertseq(get("f"), "", "nothing is left");
	t.asserteq(used(t), 0, "and no cluster");
	t.asserteq(setlen("f", big (Clusters*512+1)), -1, "longer than the volume is refused");
	t.asserteq(used(t), 0, "and takes nothing");
}

testGap(t: ref T)
{
	volume(t);
	fd := put(t, "f", rep("a", 500));
	setlen("f", big 10);
	t.asserteq(sys->pwrite(fd, array of byte "end", 3, big 1000), 3, "a write past the end");
	t.assert(get("f") == rep("a", 10)+rep("\0", 990)+"end", "zeros are between");
	t.asserteq(sys->pwrite(fd, array of byte "end", 3, big 16r7ffffff0), -1, "a write past the volume is refused");
	fd = nil;
	t.asserteq(used(t), 2, "and leaves no cluster taken");
}

testCase(t: ref T)
{
	volume(t);
	put(t, "readme.txt", "hello");
	d := sys->nulldir;
	d.name = "ReadMe.TXT";
	t.asserteq(sys->wstat(MNT+"/readme.txt", d), 0, "a name's case is changed");
	t.assertseq(get("readme.txt"), "hello", "it is the same file");
	(ok, s) := sys->stat(MNT+"/readme.txt");
	t.assert(ok >= 0 && s.name == "ReadMe.TXT", "by its new name");
	put(t, "other", "there");
	d.name = "OTHER";
	t.asserteq(sys->wstat(MNT+"/readme.txt", d), -1, "another file's name, in capitals, is refused");
	t.assertseq(get("other"), "there", "that file is as it was");
}

testOpen(t: ref T)
{
	volume(t);
	fd := put(t, "a", "gone");
	t.asserteq(sys->remove(MNT+"/a"), 0, "a file that is open is removed");
	put(t, "b", "kept");
	t.asserteq(sys->pwrite(fd, array of byte "XXXX", 4, big 0), -1, "a write to it is refused");
	t.assertseq(get("b"), "kept", "the file with its place is as it was");

	fd = put(t, "c", rep("c", 1500));
	nfd := sys->create(MNT+"/c", Sys->OWRITE, 8r666);	# cut short by another
	put(t, "d", rep("d", 1500));
	sys->write(fd, array of byte "more", 4);
	t.assert(get("d") == rep("d", 1500), "a file is not written in clusters it no longer has");
	nfd = nil;
}

testRclose(t: ref T)
{
	volume(t);
	fd := sys->create(MNT+"/tmp", Sys->ORDWR|Sys->ORCLOSE, 8r666);
	sys->write(fd, array of byte "x", 1);
	t.assertseq(get("tmp"), "x", "a file to be removed is there while it is open");
	fd = nil;
	(ok, nil) := sys->stat(MNT+"/tmp");
	t.asserteq(ok, -1, "and not once it is closed");
	t.asserteq(used(t), 0, "nor any cluster of it");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	sh = load Sh Sh->PATH;
	if(testing == nil || sh == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	for(; args != nil; args = tl args)
		if(hd args == "-v")
			testing->verbose(1);
	sys->pctl(Sys->FORKNS, nil);
	sys->create(MNT, Sys->OREAD, Sys->DMDIR|8r755);

	run("Length", testLength);
	run("Gap", testGap);
	run("Case", testCase);
	run("Open", testOpen);
	run("RemoveOnClose", testRclose);

	sys->unmount(nil, MNT);
	sys->remove(IMG);
	sys->remove(MNT);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
