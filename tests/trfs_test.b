implement TrfsTest;

#
# trfs(4), which serves the host's files at /n/local with blanks in
# their names shown as another character, and mntgen(4), whose
# directories are there while they are used.
#
# Model: random files and directories, blanks in their names, made,
# written, renamed and removed through trfs and beneath it; the two
# views are the same tree at each check, read by several at once.
#
# trfs_test [-v] [-n steps] [-s seed]
#

include "sys.m";
	sys: Sys;
	Dir: import sys;

include "draw.m";

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

TrfsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/trfs_test.b";

passed := 0;
failed := 0;
skipped := 0;
steps := 250;
seed := 1;

base: string;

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

Shown: con '␣';

tr(s: string, a, b: int): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == a)
			s[i] = b;
	return s;
}

mkdir(p: string): int
{
	fd := sys->create(p, Sys->OREAD, Sys->DMDIR|8r777);
	return fd != nil;
}

put(p: string, s: string): int
{
	fd := sys->create(p, Sys->OWRITE, 8r666);
	b := array of byte s;
	return fd != nil && sys->write(fd, b, len b) == len b;
}

get(p: string): string
{
	fd := sys->open(p, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("cannot open: %r");
	s := "";
	buf := array[1024] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return s;
}

names(p: string): list of string
{
	fd := sys->open(p, Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of string;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return l;
		for(i := 0; i < n; i++){
			s := d[i].name;
			if(d[i].mode & Sys->DMDIR)
				s += "/";
			# in the order of the names as shown
			r: list of string;
			for(; l != nil && tr(hd l, ' ', Shown) < tr(s, ' ', Shown); l = tl l)
				r = hd l :: r;
			l = s :: l;
			for(; r != nil; r = tl r)
				l = hd r :: l;
		}
	}
}

# the tree at p as text, names as trfs shows them
tree(p: string, shown: int): string
{
	r := "";
	for(l := names(p); l != nil; l = tl l){
		s := hd l;
		n := s;
		if(!shown)
			n = tr(n, ' ', Shown);
		if(s[len s - 1] == '/'){
			s = s[0:len s - 1];
			r += n + "{" + tree(p + "/" + s, shown) + "}";
		}else
			r += n + "=" + get(p + "/" + s) + ";";
	}
	return r;
}

rmtree(p: string)
{
	for(l := names(p); l != nil; l = tl l){
		s := hd l;
		if(s[len s - 1] == '/')
			rmtree(p + "/" + s[0:len s - 1]);
		else
			sys->remove(p + "/" + s);
	}
	sys->remove(p);
}

name(): string
{
	# few, so that they meet
	return (array[] of {"a", "a b", " a", "b  c", "é x", "a.b", "long name with many blanks in it to grow when shown"})[rand->rand(7)];
}

# a directory that is there, as it is beneath
somedir(): string
{
	d := "";
	for(;;){
		l := names(base + "/real" + d);
		k := 0;
		for(m := l; m != nil; m = tl m)
			if((hd m)[len hd m - 1] == '/')
				k++;
		if(k == 0 || rand->rand(3) == 0)
			return d;
		k = rand->rand(k);
		for(m = l; m != nil; m = tl m)
			if((hd m)[len hd m - 1] == '/' && k-- == 0)
				break;
		d += "/" + (hd m)[0:len hd m - 1];
	}
}

same(t: ref T, what: string): int
{
	a := tree(base + "/real", 0);
	b := tree(base + "/view", 1);
	if(a == b)
		return 1;
	t.error(sys->sprint("%s: the views differ\nbeneath %s\nshown   %s", what, a, b));
	return 0;
}

viewer(c: chan of string)
{
	c <-= tree(base + "/view", 1);
}

testModel(t: ref T)
{
	for(i := 0; i < steps; i++){
		d := somedir();
		n := name();
		root := base + "/real";
		if(rand->rand(4) != 0){		# most of it through trfs
			root = base + "/view";
			d = tr(d, ' ', Shown);
			n = tr(n, ' ', Shown);
		}
		p := root + d + "/" + n;
		what: string;
		case rand->rand(6) {
		0 or 1 =>
			what = "mkdir " + p;
			(ok, nil) := sys->stat(p);
			if(ok < 0)
				mkdir(p);
		2 or 3 =>
			what = "write " + p;
			(ok, dir) := sys->stat(p);
			if(ok < 0 || (dir.mode & Sys->DMDIR) == 0)
				if(!put(p, sys->sprint("%d", i)))
					t.error(sys->sprint("%d: %s: %r", i, what));
		4 =>
			what = "remove " + p;
			sys->remove(p);
		5 =>
			nd := sys->nulldir;
			nd.name = name();
			if(root == base + "/view")
				nd.name = tr(nd.name, ' ', Shown);
			what = "rename " + p + " to " + nd.name;
			(ok, nil) := sys->stat(root + d + "/" + nd.name);
			if(ok < 0)
				sys->wstat(p, nd);
		}
		if(i % 10 == 9 && !same(t, sys->sprint("seed %d step %d, %s", seed, i, what)))
			return;
	}
	want := tree(base + "/real", 0);
	c := chan of string;
	for(i = 0; i < 8; i++)
		spawn viewer(c);
	bad := 0;
	for(i = 0; i < 8; i++)
		if(<-c != want)
			bad++;
	t.asserteq(bad, 0, "of eight readers at once, those shown another tree");
}

# a directory of more than one read, every name longer as shown
testLarge(t: ref T)
{
	d := base + "/real/large";
	mkdir(d);
	for(i := 0; i < 700; i++)
		put(sys->sprint("%s/a name of %d with blanks", d, i), "");
	l := names(base + "/view/large");
	n := 0;
	bad := 0;
	for(m := l; m != nil; m = tl m){
		n++;
		for(i = 0; i < len hd m; i++)
			if((hd m)[i] == ' ')
				bad++;
		if(tl m != nil && hd m == hd tl m)
			bad++;
	}
	t.asserteq(n, 700, "every name is listed");
	t.asserteq(bad, 0, "once, with no blank");
	rmtree(d);
}

procs(): int
{
	fd := sys->open("/prog", Sys->OREAD);
	t := 0;
	while(((n, nil) := sys->dirread(fd)).t0 > 0)
		t += n;
	return t;
}

trfs(args: list of string, done: chan of string)
{
	c := load Command "/dis/trfs.dis";
	{
		c->init(nil, args);
	} exception e {
	"*" =>
		done <-= e;
		exit;
	}
	done <-= nil;
}

mounttrfs(): string
{
	done := chan of string;
	spawn trfs("trfs" :: base + "/real" :: base + "/view" :: nil, done);
	return <-done;
}

# the two halves of trfs held each other's pipe open
testUnmount(t: ref T)
{
	sys->sleep(200);
	was := procs();
	for(i := 0; i < 5; i++){
		t.assertnil(mounttrfs(), "mounted");
		names(base + "/view");
		sys->unmount(nil, base + "/view");
	}
	for(i = 0; i < 30 && procs() > was; i++)
		sys->sleep(100);
	t.asserteq(procs() - was, 0, "processes left by five trfs unmounted");
}

mntgen(fd: ref Sys->FD)
{
	sys->pctl(Sys->FORKFD, nil);
	sys->dup(fd.fd, 0);
	fd = nil;
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	c := load Command "/dis/mntgen.dis";
	c->init(nil, "mntgen" :: nil);
}

inside(d: string, c: chan of int)
{
	sys->pctl(Sys->FORKNS, nil);	# a directory of our own
	if(sys->chdir(d) >= 0){
		sys->stat("nothing");
		sys->stat("no/thing");
		sys->stat("../" + "up");
		sys->open("nothing", Sys->OREAD);
	}
	sys->chdir("/");
	c <-= 1;
}

testMntgen(t: ref T)
{
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	spawn mntgen(p[1]);
	p[1] = nil;
	m := base + "/gen";
	if(sys->mount(p[0], nil, m, Sys->MREPL, nil) < 0)
		t.fatal(sys->sprint("cannot mount mntgen: %r"));
	p = nil;
	c := chan of int;
	fds := array[4] of ref Sys->FD;
	for(i := 0; i < steps; i++){
		n := sys->sprint("%s/d%d", m, rand->rand(6));
		case rand->rand(5) {
		0 =>
			fds[rand->rand(len fds)] = sys->open(n, Sys->OREAD);
		1 =>
			sys->stat(n + "/under");
		2 =>
			spawn inside(n, c);
			<-c;
		3 =>
			if(sys->remove(n) >= 0)
				t.error("removed " + n);
		4 =>
			fds[rand->rand(len fds)] = nil;
		}
		# one held is there
		k := rand->rand(len fds);
		if(fds[k] != nil){
			(ok, d) := sys->fstat(fds[k]);
			found := 0;
			for(l := names(m); l != nil; l = tl l)
				if(ok >= 0 && hd l == d.name + "/")
					found = 1;
			if(!found){
				t.error(sys->sprint("seed %d step %d: a directory held open is not listed", seed, i));
				break;
			}
		}
	}
	for(i = 0; i < len fds; i++)
		fds[i] = nil;
	left := "";
	for(l := names(m); l != nil; l = tl l)
		left += " " + hd l;
	t.assertseq(left, "", "directories listed when none is used");
	sys->unmount(nil, m);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	rand = load Rand Rand->PATH;
	if(testing == nil || rand == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	testing->own();
	sys->pctl(Sys->FORKNS, nil);

	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" =>
			if(tl a != nil){
				a = tl a;
				steps = int hd a;
			}
		"-s" =>
			if(tl a != nil){
				a = tl a;
				seed = int hd a;
			}
		}
	rand->init(seed);

	# the time: another emulator on this /tmp has the same pids
	base = sys->sprint("/tmp/trfs_test.%d.%s", sys->pctl(0, nil), get("/dev/time"));
	mkdir(base);
	mkdir(base + "/real");
	mkdir(base + "/view");
	mkdir(base + "/gen");
	run("Unmount", testUnmount);
	e := mounttrfs();
	if(e != nil){
		sys->print("FAIL: trfs: %s\n", e);
		failed++;
	}else{
		run("Model", testModel);
		run("Large", testLarge);
		sys->unmount(nil, base + "/view");
	}
	run("Mntgen", testMntgen);
	rmtree(base);

	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
