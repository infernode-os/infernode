implement DirnamesTest;

#
# The names in a directory come from whoever serves it, and programs put
# them after the directory's own name to reach the file.  A server that
# gives "..", or a name with a slash in it, had rm -r of its mount remove
# files beside the mount, and one that gives "", "." or "/" had it go
# round the same directory for ever.  (A slash was refused, but only in
# a name of less than 64 bytes.)  sys->dirread leaves such entries out.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "sh.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "testing.m";
	testing: Testing;
	T: import testing;

DirnamesTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/dirnames_test.b";

passed := 0;
failed := 0;
skipped := 0;
dir: string;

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

qid(path: int, isdir: int): Sys->Qid
{
	if(isdir)
		return Sys->Qid(big path, 0, Sys->QTDIR);
	return Sys->Qid(big path, 0, 0);
}

entry(name: string, path: int, isdir: int): Sys->Dir
{
	d := sys->zerodir;
	d.name = name;
	d.uid = d.gid = d.muid = "x";
	d.qid = qid(path, isdir);
	d.mode = 8r777;
	if(isdir)
		d.mode |= Sys->DMDIR;
	return d;
}

# a directory of these names, one to a read, each a directory if isdir;
# nothing in it can be removed
serve(fd: ref Sys->FD, names: array of string, isdir: int)
{
	sys->pctl(Sys->NEWFD, fd.fd :: nil);
	fd = sys->fildes(fd.fd);
	node := array[4096] of {* => 0};	# by fid: 0 the root, n names[n-1]
	at := array[4096] of {* => 0};
	while((m := Tmsg.read(fd, 0)) != nil){
		r: ref Rmsg;
		pick t := m {
		Version =>
			r = ref Rmsg.Version(t.tag, 8192, "9P2000");
		Attach =>
			node[t.fid] = 0;
			r = ref Rmsg.Attach(t.tag, qid(0, 1));
		Walk =>
			r = ref Rmsg.Error(t.tag, "file does not exist");
			if(len t.names == 0){
				node[t.newfid] = node[t.fid];
				r = ref Rmsg.Walk(t.tag, nil);
			}else if(len t.names == 1 && node[t.fid] == 0)
				for(i := 0; i < len names; i++)
					if(names[i] == t.names[0]){
						node[t.newfid] = i+1;
						r = ref Rmsg.Walk(t.tag, array[] of {qid(i+1, isdir)});
					}
		Open =>
			at[t.fid] = 0;
			n := node[t.fid];
			r = ref Rmsg.Open(t.tag, qid(n, n == 0 || isdir), 0);
		Read =>
			b := array[0] of byte;
			if(node[t.fid] == 0 && at[t.fid] < len names){
				i := at[t.fid]++;
				b = styx->packdir(entry(names[i], i+1, isdir));
			}
			r = ref Rmsg.Read(t.tag, b);
		Stat =>
			n := node[t.fid];
			if(n == 0)
				r = ref Rmsg.Stat(t.tag, entry("/", 0, 1));
			else
				r = ref Rmsg.Stat(t.tag, entry(names[n-1], n, isdir));
		Clunk =>
			r = ref Rmsg.Clunk(t.tag);
		* =>
			r = ref Rmsg.Error(m.tag, "permission denied");
		}
		a := r.pack();
		sys->write(fd, a, len a);
	}
}

mounted(t: ref T, names: array of string, isdir: int)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	spawn serve(p[1], names, isdir);
	p[1] = nil;
	if(sys->mount(p[0], nil, dir+"/m", Sys->MREPL, nil) < 0)
		t.fatal(sys->sprint("mount: %r"));
}

long(name: string): string
{
	s := "";
	for(i := 0; i < 35; i++)
		s += "./";
	return s + name;
}

testListed(t: ref T)
{
	mounted(t, array[] of {"..", "a", ".", "", "/", long("../mine"), "b c", "...", ".x"}, 0);
	fd := sys->open(dir+"/m", Sys->OREAD);
	got := "";
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n < 0)
			t.error(sys->sprint("dirread: %r"));
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			got += "|" + d[i].name;
	}
	sys->unmount(nil, dir+"/m");
	t.assertseq(got, "|a|b c|...|.x", "the names that are names, those after the others too");
}

rm(done: chan of int)
{
	sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	done <-= sys->pctl(0, nil);
	null := sys->open("/dev/null", Sys->OWRITE);
	if(null != nil)
		sys->dup(null.fd, 2);
	c := load Command "/dis/rm.dis";
	{
		c->init(nil, "rm" :: "-r" :: dir+"/m" :: nil);
	} exception {
	"*" =>
		;
	}
	done <-= 0;
}

timer(c: chan of int)
{
	sys->sleep(5000);
	c <-= 1;
}

testRemoved(t: ref T)
{
	bad := array[] of {long("../mine"), long("../sub"), "..", ".", "", "/"};
	for(i := 0; i < len bad; i++)
		for(isdir := 0; isdir < 2; isdir++){
			sys->create(dir+"/mine", Sys->OWRITE, 8r600);
			sys->create(dir+"/sub", Sys->OREAD, Sys->DMDIR|8r700);
			sys->create(dir+"/sub/too", Sys->OWRITE, 8r600);
			mounted(t, array[] of {bad[i]}, isdir);
			done := chan[2] of int;
			spawn rm(done);
			pid := <-done;
			tick := chan[1] of int;
			spawn timer(tick);
			alt {
			<-done =>
				;
			<-tick =>
				ctl := sys->open("/prog/"+string pid+"/ctl", Sys->OWRITE);
				sys->fprint(ctl, "killgrp");
				sys->unmount(nil, dir+"/m");
				t.fatal(sys->sprint("rm -r of a directory holding %q does not end", bad[i]));
			}
			sys->unmount(nil, dir+"/m");
			t.assert(sys->stat(dir+"/mine").t0 >= 0 && sys->stat(dir+"/sub/too").t0 >= 0,
				sys->sprint("rm -r of a directory holding %q leaves the files beside it", bad[i]));
		}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	styx = load Styx Styx->PATH;
	if(testing == nil || styx == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	styx->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	sys->pctl(Sys->FORKNS, nil);
	dir = "/tmp/dirnames." + string sys->pctl(0, nil);
	sys->create(dir, Sys->OREAD, Sys->DMDIR|8r700);
	sys->create(dir+"/m", Sys->OREAD, Sys->DMDIR|8r700);

	run("Dirnames/Listed", testListed);
	run("Dirnames/Removed", testRemoved);

	for(l := "/sub/too" :: "/sub" :: "/mine" :: "/m" :: "" :: nil; l != nil; l = tl l)
		sys->remove(dir + hd l);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
