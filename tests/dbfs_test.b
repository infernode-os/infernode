implement DbfsTest;

#
# dbfs(4) and rawdbfs, records kept in one file and served as files:
# random records made, rewritten and removed, with the server ended and
# started again on its file, are what a model of them says; what a
# server cannot keep it refuses, and with no room on the disk the
# records it had are still there.
#
# dbfs_test [-v] [-n steps] [-s seed]
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

DbfsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/dbfs_test.b";

passed := 0;
failed := 0;
skipped := 0;
steps := 600;
seed := 1;

base, mnt: string;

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
	sys->unmount(nil, mnt);
}

command(name: string, args: list of string, done: chan of string)
{
	c := load Command "/dis/" + name + ".dis";
	{
		c->init(nil, name :: args);
	} exception e {
	"*" =>
		done <-= e;
		exit;
	}
	done <-= nil;
}

serve(t: ref T, cmd, file: string, args: list of string)
{
	sys->unmount(nil, mnt);
	done := chan of string;
	spawn command(cmd, "-e" :: concat(args, file :: mnt :: nil), done);
	if((e := <-done) != nil)
		t.fatal(sys->sprint("%s %s: %s", cmd, file, e));
}

concat(a, b: list of string): list of string
{
	if(a == nil)
		return b;
	return hd a :: concat(tl a, b);
}

readfile(f: string): (array of byte, string)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	r := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0){
		a := array[len r + n] of byte;
		a[0:] = r;
		a[len r:] = buf[0:n];
		r = a;
	}
	if(n < 0)
		return (nil, sys->sprint("%r"));
	return (r, nil);
}

store(f: string, b: array of byte): string
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("%r");
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("%r");
	return nil;
}

# a new record, and its name
add(b: array of byte): (string, string)
{
	fd := sys->open(mnt + "/new", Sys->ORDWR);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	(nil, d) := sys->fstat(fd);
	if(sys->write(fd, b, len b) != len b)
		return (d.name, sys->sprint("%r"));
	return (d.name, nil);
}

names(): list of string
{
	fd := sys->open(mnt, Sys->OREAD);
	l: list of string;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return l;
		for(i := 0; i < n; i++)
			l = d[i].name :: l;
	}
}

same(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

Rec: adt {
	name:	string;
	data:	array of byte;
};

# lines, for dbfs; anything, for rawdbfs
data(text, most: int): array of byte
{
	n := 1 + rand->rand(most);
	if(rand->rand(4) != 0)
		n = 1 + rand->rand(60);
	b := array[n] of byte;
	for(i := 0; i < n; i++)
		if(text){
			b[i] = byte (' ' + rand->rand(95));
			if(i > 0 && b[i-1] != byte '\n' && rand->rand(20) == 0)
				b[i] = byte '\n';
		}else
			b[i] = byte rand->rand(256);
	if(text){
		if(n > 1 && b[n-2] == byte '\n')
			b[n-2] = byte 'x';
		if(n == 1)
			return array of byte "x\n";
		b[n-1] = byte '\n';
	}
	return b;
}

# are the files served those of the model?
check(t: ref T, m: list of ref Rec, what: string): int
{
	l := names();
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	k := 1;		# new
	for(r := m; r != nil; r = tl r){
		k++;
		(b, e) := readfile(mnt + "/" + (hd r).name);
		if(e != nil || !same(b, (hd r).data)){
			t.error(sys->sprint("%s: record %s: %d bytes, %s; want %d", what, (hd r).name, len b, e, len (hd r).data));
			return 0;
		}
	}
	if(n != k){
		t.error(sys->sprint("%s: %d files listed, want %d", what, n, k));
		return 0;
	}
	return 1;
}

# after a restart records have other names: each by what it holds
rename(t: ref T, m: list of ref Rec): int
{
	for(r := m; r != nil; r = tl r)
		(hd r).name = nil;
	for(l := names(); l != nil; l = tl l){
		if(hd l == "new")
			continue;
		(b, nil) := readfile(mnt + "/" + hd l);
		for(r = m; r != nil; r = tl r)
			if((hd r).name == nil && same(b, (hd r).data)){
				(hd r).name = hd l;
				break;
			}
		if(r == nil){
			t.error(sys->sprint("a record of %d bytes after a restart that was not there before", len b));
			return 0;
		}
	}
	for(r = m; r != nil; r = tl r)
		if((hd r).name == nil){
			t.error(sys->sprint("a record of %d bytes gone after a restart", len (hd r).data));
			return 0;
		}
	return 1;
}

model(t: ref T, cmd: string, text: int)
{
	file := base + "/" + cmd;
	serve(t, cmd, file, nil);
	m: list of ref Rec;
	n := 0;
	for(i := 0; i < steps; i++){
		what := sys->sprint("%s, seed %d step %d", cmd, seed, i);
		e: string;
		case op := rand->rand(8) {
		0 to 2 =>
			r := ref Rec(nil, data(text, 5000));
			(r.name, e) = add(r.data);
			m = r :: m;
			n++;
		3 to 6 =>
			if(n == 0)
				continue;
			k := rand->rand(n);
			for(l := m; k > 0; k--)
				l = tl l;
			r := hd l;
			if(op < 5){
				r.data = data(text, 5000);
				e = store(mnt + "/" + r.name, r.data);
				break;
			}
			if(sys->remove(mnt + "/" + r.name) < 0)
				e = sys->sprint("remove: %r");
			nl: list of ref Rec;
			for(l = m; l != nil; l = tl l)
				if(hd l != r)
					nl = hd l :: nl;
			m = nl;
			n--;
		7 =>
			if(rand->rand(5) == 0){
				what += ", restarted";
				serve(t, cmd, file, nil);
				if(!rename(t, m)){
					t.log(what);
					return;
				}
			}
		}
		if(e != nil){
			t.error(what + ": " + e);
			return;
		}
		if(i % 10 == 0 && !check(t, m, what))
			return;
	}
	check(t, m, cmd + ", at the end");
}

testDbfs(t: ref T)
{
	model(t, "dbfs", 1);
}

testRawdbfs(t: ref T)
{
	model(t, "rawdbfs", 0);
}

bytes(n: int): array of byte
{
	return array[n] of {* => byte 'a'};
}

testRefused(t: ref T)
{
	serve(t, "dbfs", base + "/text", nil);
	(n, e) := add(array of byte "one\ntwo\n");
	t.assertnil(e, "a record");
	f := mnt + "/" + n;
	# an odd count of bytes with no newline ended the server
	bad := array[] of {"a", "abc", "abcde\nfgh", "\n", "a\n\nb\n", "ab\n\nc\n"};
	for(i := 0; i < len bad; i++)
		t.assert(store(f, array of byte bad[i]) != nil, sys->sprint("%q is no record", bad[i]));
	(b, nil) := readfile(f);
	t.assertseq(string b, "one\ntwo\n", "and the record is as it was");
	(b, e) = readfile(f + "x");
	t.assert(e != nil, "a name that is a number and more is no record's");

	big1 := bytes(200000);
	for(i = 0; i < len big1; i += 50)
		big1[i+49] = byte '\n';
	t.assert(store(f, big1) != nil, "a record longer than a message is refused");
	(b, nil) = readfile(f);
	t.assertseq(string b, "one\ntwo\n", "not kept in part");

	fd := sys->open(f, Sys->ORDWR);
	sys->remove(f);
	t.assert(sys->write(fd, array of byte "back\n", 5) < 0, "a record removed is not written");
	fd = nil;

	serve(t, "rawdbfs", base + "/raw", nil);
	(n, e) = add(array of byte "one");
	t.assertnil(e, "a raw record");
	f = mnt + "/" + n;
	t.assertnil(store(f, bytes(9999)), "9999 bytes, as many as a header can say");
	t.assert(store(f, bytes(10000)) != nil, "10000 are refused");
	serve(t, "rawdbfs", base + "/raw", nil);
	(b, e) = readfile(mnt + "/0");
	l := 0;
	for(nl := names(); nl != nil; nl = tl nl)
		if(hd nl != "new")
			(b, e) = readfile(mnt + "/" + hd nl);
		else
			l++;
	t.assert(e == nil && len b == 9999 && l == 1, "and the file is still read");
}

testListed(t: ref T)
{
	for(l := "dbfs" :: "rawdbfs" :: nil; l != nil; l = tl l){
		serve(t, hd l, base + "/many." + hd l, nil);
		for(i := 0; i < 300; i++)
			add(array of byte sys->sprint("record %d\n", i));
		n := 0;
		for(nl := names(); nl != nil; nl = tl nl)
			n++;
		t.asserteq(n, 301, hd l + ": 300 records and new are listed");
	}
	serve(t, "rawdbfs", base + "/many.rawdbfs", "-x" :: nil);
	n := 0;
	for(nl := names(); nl != nil; nl = tl nl)
		n++;
	t.asserteq(n, 303, "rawdbfs -x: and index and stats");
}

# free records side by side were joined past what a header can say, and
# the file was not read again: such a file is
testJoined(t: ref T)
{
	f := base + "/joined";
	fd := sys->create(f, Sys->OWRITE, 8r600);
	b := array[12030] of {* => byte 'z'};
	b[0:] = array of byte "12020   -1\n";
	sys->write(fd, b, len b);
	sys->fprint(fd, "%4d %4d\n%s", 20, 5, "last\n");
	sys->write(fd, bytes(15), 15);
	fd = nil;
	for(i := 0; i < 2; i++){
		serve(t, "rawdbfs", f, nil);
		n := 0;
		for(l := names(); l != nil; l = tl l)
			if(hd l != "new"){
				n++;
				(d, nil) := readfile(mnt + "/" + hd l);
				t.assertseq(string d, "last\n", "the record after what was free");
			}
		t.asserteq(n, 1, "is all there is");
	}
}

# a record that cannot be read, its file cut short, was read as empty
testUnread(t: ref T)
{
	f := base + "/cut";
	serve(t, "rawdbfs", f, nil);
	(empty, nil) := add(nil);
	(nil, e) := add(bytes(9000));
	t.assertnil(e, "a record");
	(n, e1) := add(bytes(9000));
	t.assertnil(e1, "and another");
	d := sys->nulldir;
	d.length = big 9100;
	t.asserteq(sys->wstat(f, d), 0, "the file is cut");
	(nil, e) = readfile(mnt + "/" + n);
	t.assert(e != nil, "a record that is gone is an error");
	if(empty != nil){
		(nil, e) = readfile(mnt + "/" + empty);
		t.assertnil(e, "an empty one is not");
	}
}

testFull(t: ref T)
{
	small := base + "/small";
	fd := sys->create(small, Sys->OREAD, Sys->DMDIR|8r777);
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	spawn memfs(small, done := chan of string);
	if((e := <-done) != nil)
		t.skip("memfs: " + e);
	for(l := "dbfs" :: "rawdbfs" :: nil; l != nil; l = tl l){
		f := small + "/" + hd l;
		serve(t, hd l, f, nil);
		m: list of ref Rec;
		for(i := 0; i < 8; i++){
			r := ref Rec(nil, data(1, 1500));
			(r.name, e) = add(r.data);
			t.assertnil(e, "a record");
			m = r :: m;
		}
		fd = sys->create(small + "/fill", Sys->OWRITE, 8r600);
		{
			while(sys->write(fd, bytes(512), 512) == 512)
				;
		}
		n := 0;
		for(i = 0; i < 40; i++){
			r := hd m;
			d := data(1, 5000);
			if(rand->rand(2))
				(nil, e) = add(d);
			else if((e = store(mnt + "/" + r.name, d)) == nil)
				r.data = d;
			if(e != nil)
				n++;
			for(k := m; k != nil; k = tl k){
				(b, nil) := readfile(mnt + "/" + (hd k).name);
				if(!same(b, (hd k).data)){
					t.error(sys->sprint("%s, disk full, step %d: a record is lost", hd l, i));
					i = 1000;
					break;
				}
			}
		}
		t.assert(n > 0, hd l + ": the disk was full");
		serve(t, hd l, f, nil);
		have := 0;
		for(k := m; k != nil; k = tl k)
			for(nl := names(); nl != nil; nl = tl nl)
				if(hd nl != "new" && same(readfile(mnt + "/" + hd nl).t0, (hd k).data)){
					have++;
					break;
				}
		t.asserteq(have, 8, hd l + ": the records there after a restart");
		sys->unmount(nil, mnt);
		fd = nil;
		sys->remove(small + "/fill");
		sys->remove(f);
	}
	sys->unmount(nil, small);
}

memfs(dir: string, done: chan of string)
{
	command("memfs", "-m" :: "60000" :: dir :: nil, done);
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
	(b, nil) := readfile("/dev/time");
	base = sys->sprint("/tmp/dbfs_test.%d.%s", sys->pctl(0, nil), string b);
	mnt = base + "/mnt";
	sys->create(base, Sys->OREAD, Sys->DMDIR|8r777);
	sys->create(mnt, Sys->OREAD, Sys->DMDIR|8r777);

	run("Dbfs", testDbfs);
	run("Rawdbfs", testRawdbfs);
	run("Refused", testRefused);
	run("Listed", testListed);
	run("Joined", testJoined);
	run("Unread", testUnread);
	run("Full", testFull);

	for(l := "dbfs" :: "rawdbfs" :: "text" :: "raw" :: "many.dbfs" :: "many.rawdbfs" :: "joined" :: "small" :: "mnt" :: nil; l != nil; l = tl l){
		sys->remove(base + "/" + hd l);
		sys->remove(base + "/" + hd l + ".new");
	}
	sys->remove(base);

	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
