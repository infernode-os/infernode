implement ReadaheadTest;

#
# A large file on a mount read from one end to the other has several
# reads in flight (parread(2)'s span, which bufio(2), cat(1) and cp(1)
# use), and nothing else has.  The mount is an export of a directory of
# this test's own through a relay, which holds each answer DELAY ms,
# counts the reads waiting at once, keeps how far they went, and can
# refuse the reads from a place on.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "parread.m";
	parread: Parread;
include "rand.m";
	rand: Rand;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "testing.m";
	testing: Testing;
	T: import testing;

ReadaheadTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/readahead_test.b";
SIZE: con 700001;
DELAY: con 5;

passed := 0;
failed := 0;
skipped := 0;
data: array of byte;
base, mnt: string;

# what the relay saw since reset; written by its one counting process
inflight, most, nreads: int;
far: big;
refuse := big -1;
count: chan of (int, big);
reset: chan of int;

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

counter()
{
	for(;;) alt {
	(d, end) := <-count =>
		inflight += d;
		if(d > 0)
			nreads++;
		if(inflight > most)
			most = inflight;
		if(end > far)
			far = end;
	<-reset =>
		most = nreads = 0;
		far = big 0;
	}
}

# requests: from the mount to the export, reads counted
tagread := array[65536] of {* => 0};

up(from, dest: ref Sys->FD, back: chan of array of byte)
{
	for(;;){
		(b, err) := styx->readmsg(from, 1<<20);
		if(b == nil || err != nil)
			return;
		(nil, m) := Tmsg.unpack(b);
		pick r := m {
		Read =>
			count <-= (1, r.offset + big r.count);
			if(refuse >= big 0 && r.offset + big r.count > refuse){
				spawn later(back, ref Rmsg.Error(r.tag, "refused here"), 1);
				continue;
			}
			tagread[r.tag] = 1;
		}
		sys->write(dest, b, len b);
	}
}

down(from: ref Sys->FD, back: chan of array of byte)
{
	for(;;){
		(b, err) := styx->readmsg(from, 1<<20);
		if(b == nil || err != nil){
			back <-= nil;
			return;
		}
		(nil, m) := Rmsg.unpack(b);
		isread := tagread[m.tag];
		tagread[m.tag] = 0;
		spawn later(back, m, isread);
	}
}

later(back: chan of array of byte, m: ref Rmsg, isread: int)
{
	sys->sleep(DELAY);
	if(isread)
		count <-= (-1, big 0);
	back <-= m.pack();
}

writer(dest: ref Sys->FD, back: chan of array of byte)
{
	while((b := <-back) != nil)
		sys->write(dest, b, len b);
}

mountit(): string
{
	a := array[2] of ref Sys->FD;
	b := array[2] of ref Sys->FD;
	if(sys->pipe(a) < 0 || sys->pipe(b) < 0)
		return sys->sprint("pipe: %r");
	sync := chan of int;
	spawn exporter(a[0], sync);
	<-sync;
	a[0] = nil;
	back := chan of array of byte;
	spawn up(b[1], a[1], back);
	spawn down(a[1], back);
	spawn writer(b[1], back);
	if(sys->mount(b[0], nil, mnt, Sys->MREPL, nil) < 0)
		return sys->sprint("mount: %r");
	return nil;
}

exporter(fd: ref Sys->FD, sync: chan of int)
{
	sync <-= 1;
	sys->export(fd, base, Sys->EXPWAIT);
}

start()
{
	reset <-= 1;
	refuse = big -1;
}

same(b: array of byte, n, off: int): int
{
	for(i := 0; i < n; i++)
		if(b[i] != data[off+i])
			return 0;
	return 1;
}

# standard output of a command, and its status
output(cmd: string, args: list of string, name: string): (array of byte, string)
{
	r := chan of string;
	spawn command(cmd, args, name, r);
	st := <-r;
	fd := sys->open(name, Sys->OREAD);
	b := array[SIZE+100] of byte;
	n := sys->readn(fd, b, len b);
	if(n < 0)
		n = 0;
	return (b[0:n], st);
}

command(cmd: string, args: list of string, name: string, r: chan of string)
{
	sys->pctl(Sys->FORKFD, nil);
	fd := sys->create(name, Sys->OWRITE, 8r666);
	sys->dup(fd.fd, 1);
	null := sys->open("/dev/null", Sys->OWRITE);
	sys->dup(null.fd, 2);
	m := load Command cmd;
	{
		m->init(nil, args);
		r <-= nil;
	} exception e {
	"*" =>
		r <-= e;
	}
}

testCat(t: ref T)
{
	start();
	(b, st) := output("/dis/cat.dis", "cat" :: mnt + "/file" :: nil, base + "/out");
	t.assertnil(st, "cat succeeds");
	t.asserteq(len b, SIZE, "every byte");
	t.assert(same(b, len b, 0), "the file's");
	t.assert(most >= 8, sys->sprint("reads in flight at once (%d)", most));
	t.log(sys->sprint("%d reads, %d at once", nreads, most));
	t.assert(far <= big (SIZE + 3*Sys->ATOMICIO), sys->sprint("none far past the end (%bd)", far));
}

testCp(t: ref T)
{
	start();
	(nil, st) := output("/dis/cp.dis", "cp" :: mnt + "/file" :: base + "/copy" :: nil, base + "/out");
	t.assertnil(st, "cp succeeds");
	fd := sys->open(base + "/copy", Sys->OREAD);
	b := array[SIZE+100] of byte;
	n := sys->readn(fd, b, len b);
	t.asserteq(n, SIZE, "every byte");
	t.assert(n > 0 && same(b, n, 0), "the file's");
	t.assert(most >= 8, sys->sprint("reads in flight at once (%d)", most));
}

testLines(t: ref T)
{
	start();
	f := bufio->open(mnt + "/file", Bufio->OREAD);
	n := 0;
	bad := 0;
	while((s := f.gets('\n')) != nil){
		b := array of byte s;
		if(n + len b > SIZE || !same(b, len b, n))
			bad++;
		n += len b;
	}
	t.asserteq(n, SIZE, "every byte of the lines");
	t.asserteq(bad, 0, "each line the file's");
	t.assert(f.offset() == big SIZE, "and the place is the end");
	t.assert(most >= 8, sys->sprint("reads in flight at once (%d)", most));
	# back to the start of what it no longer holds
	t.assert(f.seek(big 5, 0) == big 5, "seek back");
	b := array[10] of byte;
	t.asserteq(f.read(b, 10), 10, "read there");
	t.assert(same(b, 10, 5), "what is there");
	t.asserteq(f.write(b, 10), Bufio->ERROR, "a file open to read is not written");
	t.asserteq(f.putb(byte 'x'), Bufio->ERROR, "nor a byte of it");
}

testLittle(t: ref T)
{
	start();
	f := bufio->open(mnt + "/file", Bufio->OREAD);
	f.gets('\n');
	t.assert(far <= big Sys->ATOMICIO, sys->sprint("one line reads no further than a buffer (%bd)", far));
	# here and there in the file: a buffer for each
	for(i := 0; i < 20; i++){
		off := rand->rand(SIZE - 200);
		f.seek(big off, 0);
		b := array[100] of byte;
		t.asserteq(f.read(b, 100), 100, "read at a place");
		t.assert(same(b, 100, off), "what is there");
	}
	t.asserteq(most, 1, "seeking about, one read at a time");
	t.assert(nreads <= 45, sys->sprint("and no more than it needs (%d)", nreads));
}

testShared(t: ref T)
{
	start();
	fd := sys->open(mnt + "/file", Sys->OREAD);
	f := bufio->fopen(fd, Bufio->OREAD);
	b := array[100000] of byte;
	t.asserteq(f.read(b, len b), len b, "read");
	t.asserteq(most, 1, "a descriptor given is read one read at a time");
	t.assert(far <= big (len b + Sys->ATOMICIO), "and no more than a buffer ahead");
}

# A service's file says it has no bytes; its reads are requests
nservice := 0;
service(fio: ref Sys->FileIO)
{
	for(;;) alt {
	(nil, nbytes, nil, rc) := <-fio.read =>
		if(rc == nil)
			continue;
		if(++nservice > 40)
			rc <-= (nil, nil);
		else {
			b := array[nbytes] of {* => byte 'x'};
			rc <-= (b, nil);
		}
	(nil, nil, nil, wc) := <-fio.write =>
		if(wc != nil)
			wc <-= (0, "no writes");
	}
}

testService(t: ref T)
{
	start();
	f := bufio->open(mnt + "/service", Bufio->OREAD);
	if(f == nil)
		t.fatal(sys->sprint("open service: %r"));
	n := 0;
	while(f.getb() >= 0)
		n++;
	t.assert(n >= 40*8000, sys->sprint("what it gave (%d)", n));
	t.asserteq(most, 1, "a service's file is read one read at a time");
	start();
	nservice = 0;
	(b, st) := output("/dis/cat.dis", "cat" :: mnt + "/service" :: nil, base + "/out");
	t.assertnil(st, "cat of it succeeds");
	t.assert(len b >= 40*8000, "all it gave");
	t.asserteq(most, 1, "cat reads it so too");
}

testRefused(t: ref T)
{
	at := 300000;
	start();
	refuse = big at;
	(b, st) := output("/dis/cat.dis", "cat" :: mnt + "/file" :: nil, base + "/out");
	t.assertseq(st, "fail:read error", "cat of a file that cannot be read to its end fails");
	t.assert(len b > at - 70000 && len b <= at, sys->sprint("having given what it could (%d)", len b));
	t.assert(same(b, len b, 0), "which is the file's");
	(nil, st) = output("/dis/cp.dis", "cp" :: mnt + "/file" :: base + "/copy" :: nil, base + "/out");
	t.assertnotnil(st, "cp fails");
	f := bufio->open(mnt + "/file", Bufio->OREAD);
	n := 0;
	while((c := f.getb()) >= 0)
		if(c != int data[n++])
			t.fatal("not the file's byte");
	t.asserteq(c, Bufio->ERROR, "bufio says a read failed, not the end");
	t.assert(n > at - 70000 && n <= at, sys->sprint("after what came (%d)", n));
}

# A file that grows, and one cut short, as they are read
testChanging(t: ref T)
{
	start();
	fd := sys->create(base + "/log", Sys->ORDWR, 8r666);
	sys->write(fd, data, 200000);
	f := bufio->open(mnt + "/log", Bufio->OREAD);
	b := array[SIZE] of byte;
	t.asserteq(f.read(b, 100000), 100000, "read half");
	sys->pwrite(fd, data[200000:300000], 100000, big 200000);
	t.asserteq(f.read(b[100000:], 200000), 200000, "and what it had, and what it grew by");
	t.assert(same(b, 300000, 0), "in place");
	g := bufio->open(mnt + "/log", Bufio->OREAD);
	g.read(b, 20000);
	d := sys->nulldir;
	d.length = big 30000;
	sys->wstat(base + "/log", d);
	n := g.read(b[20000:], 200000);
	t.assert(n >= 4000 && n <= 200000 && same(b, 20000+4000, 0), sys->sprint("one cut short ends (%d)", n));
}

# Random reads, lines and seeks against the bytes
testModel(t: ref T)
{
	start();
	for(round := 0; round < 12; round++){
		f := bufio->open(mnt + "/file", Bufio->OREAD);
		pos := 0;
		for(i := 0; i < 25; i++)
			case rand->rand(5) {
			0 or 1 or 2 =>
				n := 1 + rand->rand(60000);
				b := array[n] of byte;
				m := f.read(b, n);
				want := SIZE - pos;
				if(want > n)
					want = n;
				if(m != want && !(m < 0 && want == 0) || m > 0 && !same(b, m, pos))
					t.fatal(sys->sprint("round %d: read %d at %d gave %d", round, n, pos, m));
				if(m > 0)
					pos += m;
			3 =>
				s := array of byte f.gets('\n');
				if(!same(s, len s, pos))
					t.fatal(sys->sprint("round %d: line at %d", round, pos));
				pos += len s;
			4 =>
				if(rand->rand(2))
					pos = rand->rand(SIZE);
				else if((pos -= rand->rand(9000)) < 0)
					pos = 0;
				if(f.seek(big pos, 0) != big pos)
					t.fatal("seek");
			}
		t.assert(f.offset() == big pos, "the place");
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	testing->init();
	testing->own();	# the relay and the export are killed at the end (reap)
	b := array[2] of byte;
	sys->read(sys->open("/dev/random", Sys->OREAD), b, 2);
	seed := (int b[0]<<8) | int b[1];
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
		else if(hd a == "-s" && tl a != nil){
			a = tl a;
			seed = int hd a;
		}
	bufio = load Bufio Bufio->PATH;
	parread = load Parread Parread->PATH;
	rand = load Rand Rand->PATH;
	styx = load Styx Styx->PATH;
	if(bufio == nil || parread == nil || rand == nil || styx == nil){
		sys->fprint(sys->fildes(2), "cannot load a module: %r\n");
		raise "fail:load";
	}
	styx->init();
	rand->init(seed);
	sys->print("seed %d\n", seed);
	sys->pctl(Sys->FORKNS, nil);
	count = chan of (int, big);
	reset = chan of int;
	spawn counter();

	data = array[SIZE] of byte;
	for(i := 0; i < SIZE; i++)
		if(i%61 == 60)
			data[i] = byte '\n';
		else
			data[i] = byte ('!' + (i*7 + i/251)%90);
	sys->create("/tmp", Sys->OREAD, Sys->DMDIR|8r777);	# a fresh tree has none
	base = sys->sprint("/tmp/readahead-%d-%d", sys->pctl(0, nil), sys->millisec());
	mnt = base + ".mnt";
	sys->create(base, Sys->OREAD, Sys->DMDIR|8r777);
	sys->create(mnt, Sys->OREAD, Sys->DMDIR|8r777);
	fd := sys->create(base + "/file", Sys->OWRITE, 8r666);
	sys->write(fd, data, len data);
	fd = sys->create(base + "/service", Sys->OWRITE, 8r666);
	fd = nil;
	sys->bind("#s", "/chan", Sys->MBEFORE);
	fio := sys->file2chan("/chan", "readahead_test");
	if(fio != nil && sys->bind("/chan/readahead_test", base + "/service", Sys->MREPL) >= 0)
		spawn service(fio);
	if((e := mountit()) != nil){
		sys->fprint(sys->fildes(2), "%s\n", e);
		raise "fail:mount";
	}
	run("Cat", testCat);
	run("Cp", testCp);
	run("Lines", testLines);
	run("Little", testLittle);
	run("Shared", testShared);
	run("Service", testService);
	run("Refused", testRefused);
	run("Changing", testChanging);
	run("Model", testModel);
	sys->unmount(nil, mnt);
	for(l := "file" :: "service" :: "out" :: "copy" :: "log" :: nil; l != nil; l = tl l)
		sys->remove(base + "/" + hd l);
	sys->unmount(nil, base + "/service");
	sys->remove(base + "/service");
	sys->remove(base);
	sys->remove(mnt);
	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
