implement NinepStatlenTest;

#
# A stat entry too long for the 16-bit length an Rstat or a Twstat puts
# in front of it.  The entry's own size does not count itself, so the
# longest a message carries is 65535 bytes, size 65533; entries of 65536
# and 65537 bytes (size 65534 and 65535) are a directory read's, and no
# message's.
#
# Styx (appl/lib/styx.b) checked only the entry's own size, and packed
# both messages with the length mod 65536 in front: 0 or 1, then all of
# the entry, a message its own unpack refused.  The mount driver
# (emu/port/devmnt.c, os/port/devmnt.c) put a wstat's length in Fcall's
# 16-bit nstat: the Twstat went with 0 or 1 bytes of stat, small enough
# to pass the message size, and wstat returned success for a change
# never sent.  Both now refuse such an entry; the longest that fits is
# sent whole, and packdir still packs the longer ones for a directory
# read.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "testing.m";
	testing: Testing;
	T: import testing;

NinepStatlenTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/ninep_statlen_test.b";
MNT: con "/tmp/ninep_statlen_test";
MSIZE: con 128*1024;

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

# a Dir whose packed entry is total bytes, its bulk in uid
dirof(total: int): Sys->Dir
{
	d := sys->nulldir;
	d.name = "x";
	d.gid = "g";
	d.muid = "m";
	b := array[total - Styx->STATFIXLEN - 3] of {* => byte 'u'};
	d.uid = string b;
	return d;
}

g16(a: array of byte, o: int): int
{
	return int a[o] | (int a[o+1] << 8);
}

testStyx(t: ref T)
{
	most := 65535;
	d := dirof(most);
	t.asserteq(styx->packdirsize(d), most, "the Dir's entry is 65535 bytes");

	a := (ref Rmsg.Stat(1, d)).pack();
	t.assert(a != nil, "an Rstat of an entry of 65535 bytes is packed");
	if(a != nil){
		t.asserteq(g16(a, 7), most, "its length the entry's");
		(n, m) := Rmsg.unpack(a);
		t.assert(m != nil && n == len a, "and it unpacks whole");
		if(m != nil)
			pick s := m {
			Stat =>
				t.assertseq(s.stat.uid, d.uid, "with the uid packed");
			}
	}
	a = (ref Tmsg.Wstat(1, 5, d)).pack();
	t.assert(a != nil, "a Twstat of an entry of 65535 bytes is packed");
	if(a != nil){
		t.asserteq(g16(a, 11), most, "its length the entry's");
		(n, m) := Tmsg.unpack(a);
		t.assert(m != nil && n == len a, "and it unpacks whole");
	}

	for(total := 65536; total <= 65538; total++){
		d = dirof(total);
		r := ref Rmsg.Stat(1, d);
		t.asserteq(r.packedsize(), 0, sys->sprint("an Rstat of an entry of %d bytes has no size", total));
		t.assert(r.pack() == nil, sys->sprint("and is not packed (its length was %d)", total & 16rFFFF));
		w := ref Tmsg.Wstat(1, 5, d);
		t.asserteq(w.packedsize(), 0, sys->sprint("a Twstat of an entry of %d bytes has no size", total));
		t.assert(w.pack() == nil, sys->sprint("and is not packed (its length was %d)", total & 16rFFFF));
	}

	# a directory read has no outer length: an entry of 65537 bytes is one
	d = dirof(65537);
	e := styx->packdir(d);
	t.asserteq(len e, 65537, "packdir still packs an entry of 65537 bytes");
	t.asserteq(g16(e, 0), 65535, "with its own size 65535");
	(n, d2) := styx->unpackdir(e);
	t.asserteq(n, 65537, "and unpackdir reads it whole");
	t.assertseq(d2.uid, d.uid, "uid and all");
}

# a server of one directory, telling of each Twstat it is sent:
# its length and the uid of its stat ("" for none, nil for no stat)
server(fd: ref Sys->FD, wstats: chan of (int, string))
{
	for(;;){
		(a, nil) := styx->readmsg(fd, MSIZE);
		if(a == nil)
			break;
		tag := g16(a, 5);
		r: ref Rmsg;
		case int a[4] {
		Styx->Tversion =>
			msize := int a[7] | (int a[8]<<8) | (int a[9]<<16) | (int a[10]<<24);
			if(msize > MSIZE)
				msize = MSIZE;
			r = ref Rmsg.Version(tag, msize, "9P2000");
		Styx->Tattach =>
			r = ref Rmsg.Attach(tag, Sys->Qid(big 1, 0, Sys->QTDIR));
		Styx->Twalk =>
			r = ref Rmsg.Walk(tag, nil);
		Styx->Twstat =>
			(n, m) := Tmsg.unpack(a);
			uid: string;
			if(m != nil && n == len a)
				pick w := m {
				Wstat =>
					uid = w.stat.uid;
					if(uid == nil)
						uid = "";
				}
			wstats <-= (g16(a, 11), uid);
			if(uid == nil)
				r = ref Rmsg.Error(tag, "malformed Twstat");
			else
				r = ref Rmsg.Wstat(tag);
		Styx->Tclunk =>
			r = ref Rmsg.Clunk(tag);
		Styx->Tflush =>
			r = ref Rmsg.Flush(tag);
		* =>
			r = ref Rmsg.Error(tag, "not served");
		}
		b := r.pack();
		if(sys->write(fd, b, len b) != len b)
			break;
	}
	wstats <-= (-1, nil);
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

# the next Twstat the server tells of, or (-2, nil) after a second
nextwstat(wstats: chan of (int, string)): (int, string)
{
	tc := chan[1] of int;
	spawn timer(tc, 1000);
	alt{
	w := <-wstats =>
		return w;
	<-tc =>
		return (-2, nil);
	}
}

testKernel(t: ref T)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	wstats := chan[4] of (int, string);
	spawn server(p[1], wstats);
	p[1] = nil;
	if(sys->mount(p[0], nil, MNT, Sys->MREPL, "") < 0)
		t.fatal(sys->sprint("mount: %r"));
	p[0] = nil;

	# what fits is sent: the most a Twstat carries if the msize has room
	# for it, else a short one
	want := 65535;
	if(sys->wstat(MNT, dirof(want)) < 0){
		e := sys->sprint("%r");
		t.assert(contains(e, "does not fit"), "a wstat of 65535 bytes is refused only for the message size: " + e);
		t.log("the mount's message size has no room for 65535 bytes: " + e);
		(n, nil) := nextwstat(wstats);
		t.asserteq(n, -2, "and nothing is sent");
		want = 4000;
		t.assert(sys->wstat(MNT, dirof(want)) == 0, sys->sprint("a wstat of %d bytes: %r", want));
	}
	(n, uid) := nextwstat(wstats);
	t.asserteq(n, want, sys->sprint("the server is sent the stat of %d bytes", want));
	t.assertseq(uid, dirof(want).uid, "whole");

	for(total := 65536; total <= 65537; total++){
		rc := sys->wstat(MNT, dirof(total));
		e := sys->sprint("%r");
		t.asserteq(rc, -1, sys->sprint("a wstat of an entry of %d bytes is refused", total));
		t.assert(contains(e, "too long"), "saying it is too long: " + e);
		(n, nil) = nextwstat(wstats);
		if(n != -2)
			t.error(sys->sprint("the server was sent a Twstat of %d bytes of stat for an entry of %d", n, total));
	}

	# and the mount goes on working
	t.assert(sys->wstat(MNT, dirof(100)) == 0, sys->sprint("a wstat after the refusals: %r"));
	(n, uid) = nextwstat(wstats);
	t.asserteq(n, 100, "is sent");
	t.assertseq(uid, dirof(100).uid, "whole");

	sys->unmount(nil, MNT);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil || styx == nil){
		sys->fprint(sys->fildes(2), "cannot load testing or styx: %r\n");
		raise "fail:load";
	}
	styx->init();
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	sys->pctl(Sys->FORKNS, nil);
	sys->create("/tmp", Sys->OREAD, Sys->DMDIR | 8r777);
	sys->create(MNT, Sys->OREAD, Sys->DMDIR | 8r777);

	run("Styx", testStyx);
	run("Kernel", testKernel);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
