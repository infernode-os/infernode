implement PersistOps;

#
# Work on files under a directory, for tests/host/mount_persist_test.sh,
# whose mount loses its connection as it goes on.  Not a _test: it needs
# that mount.
#
#	persist_ops one dir seed n	one process: n random operations on
#		five files, each checked against what the file must hold
#	persist_ops many dir seed n	four processes each writing and
#		reading n files of its own, beside two that read dir/big
#		and are killed as they do
#
# An operation that is not repeated (create, remove, rename) may fail:
# styxpersist(2) says so.  What succeeded must be so, and a read, a write
# or an open of a file that is there must not fail.  A line that begins
# BAD is a fault, and END the end.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "rand.m";
	rand: Rand;

PersistOps: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

File: adt {
	name:	string;
	there:	int;
	unsure:	int;	# an operation on it failed
	data:	array of byte;
	fd:	ref Sys->FD;
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	rand = load Rand Rand->PATH;
	if(len args != 5){
		sys->print("BAD usage\n");
		raise "fail:usage";
	}
	a := array[5] of string;
	for(i := 0; i < len a; i++)
		(a[i], args) = (hd args, tl args);
	rand->init(int a[3]);
	if(a[1] == "one")
		one(a[2], int a[4]);
	else
		many(a[2], int a[4]);
	sys->print("END\n");
}

bad(s: string)
{
	sys->print("BAD %s\n", s);
}

one(dir: string, n: int)
{
	fs := array[5] of ref File;
	for(i := 0; i < len fs; i++)
		fs[i] = ref File("f" + string i, 0, 0, nil, nil);
	for(k := 0; k < n; k++){
		f := fs[rand->rand(len fs)];
		p := dir + "/" + f.name;
		who := string k + " " + f.name;
		case rand->rand(10) {
		0 =>
			f.fd = nil;
			f.fd = sys->create(p, Sys->ORDWR, 8r644);
			f.unsure = f.fd == nil;
			if(f.fd != nil)
				(f.there, f.data) = (1, nil);
		1 =>
			mode := Sys->ORDWR;
			trunc := rand->rand(2);
			if(trunc)
				mode |= Sys->OTRUNC;
			f.fd = nil;
			f.fd = sys->open(p, mode);
			if(f.fd == nil){
				if(f.there && !f.unsure)
					bad(sys->sprint("%s open: %r", who));
				break;
			}
			if(!f.there && !f.unsure)
				bad(who + " opened, and is not there");
			if(trunc)
				(f.there, f.unsure, f.data) = (1, 0, nil);
		2 to 5 =>
			if(f.fd == nil)
				break;
			b := array[1 + rand->rand(3000)] of {* => byte (33 + rand->rand(90))};
			o := rand->rand(len f.data + 1);
			if(sys->pwrite(f.fd, b, len b, big o) != len b){
				bad(sys->sprint("%s write: %r", who));
				(f.unsure, f.fd) = (1, nil);
				break;
			}
			if(o + len b > len f.data){
				d := array[o + len b] of byte;
				d[0:] = f.data;
				f.data = d;
			}
			f.data[o:] = b;
		6 or 7 =>
			if(f.unsure || !f.there)
				break;
			fd := f.fd;
			if(fd == nil)
				fd = sys->open(p, Sys->OREAD);
			if(fd == nil)
				bad(sys->sprint("%s open: %r", who));
			else if((e := same(fd, f.data)) != nil){
				bad(who + " " + e);
				f.unsure = 1;
			}
		8 =>
			f.fd = nil;
			if(sys->remove(p) < 0)
				f.unsure |= f.there;
			else{
				if(!f.there && !f.unsure)
					bad(who + " removed, and was not there");
				(f.there, f.unsure, f.data) = (0, 0, nil);
			}
		9 =>
			g := fs[rand->rand(len fs)];
			if(g.there || g.unsure || !f.there || f.unsure)
				break;
			f.fd = nil;
			d := sys->nulldir;
			d.name = g.name;
			if(sys->wstat(p, d) < 0)
				f.unsure = g.unsure = 1;
			else{
				(g.there, g.data, g.fd) = (1, f.data, nil);
				(f.there, f.data) = (0, nil);
			}
		}
	}
}

# nil if the file holds data and no more
same(fd: ref Sys->FD, data: array of byte): string
{
	b := array[len data + 100] of byte;
	t := 0;
	while((r := sys->pread(fd, b[t:], len b - t, big t)) > 0)
		t += r;
	if(r < 0)
		return sys->sprint("read: %r");
	if(t != len data)
		return sys->sprint("is of %d bytes, not %d", t, len data);
	for(i := 0; i < t; i++)
		if(b[i] != data[i])
			return sys->sprint("differs at %d", i);
	return nil;
}

many(dir: string, n: int)
{
	done := chan of int;
	stop := chan of int;
	for(i := 0; i < 2; i++)
		spawn killer(dir + "/big", stop);
	for(i = 0; i < 4; i++)
		spawn worker(dir, i, n, done);
	for(i = 0; i < 4; i++)
		<-done;
	for(i = 0; i < 2; i++)
		stop <-= 1;
}

worker(dir: string, id, n: int, done: chan of int)
{
	p := sys->sprint("%s/d%d", dir, id);
	for(i := 0; i < 20 && sys->stat(p).t0 < 0; i++)
		sys->create(p, Sys->OREAD, Sys->DMDIR | 8r755);
	for(i = 0; i < n; i++){
		fd := sys->create(sys->sprint("%s/f%d", p, i%3), Sys->ORDWR, 8r644);
		if(fd == nil)
			continue;
		data := array[2500] of byte;
		for(j := 0; j < len data; j++)
			data[j] = byte ('a' + (id + i + j/500)%26);
		for(j = 0; j < len data; j += 500){
			if(sys->write(fd, data[j:j+500], 500) != 500){
				bad(sys->sprint("process %d file %d write: %r", id, i));
				break;
			}
			sys->sleep(rand->rand(5));
		}
		if(j == len data && (e := same(fd, data)) != nil)
			bad(sys->sprint("process %d file %d %s", id, i, e));
	}
	done <-= 1;
}

killer(file: string, stop: chan of int)
{
	pidc := chan of int;
	for(;;){
		spawn reader(file, pidc);
		pid := <-pidc;
		sys->sleep(rand->rand(30));
		fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
		alt {
		<-stop =>
			exit;
		* =>
			;
		}
	}
}

reader(file: string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	b := array[Sys->ATOMICIO] of byte;
	for(;;){
		fd := sys->open(file, Sys->OREAD);
		if(fd == nil){
			bad(sys->sprint("%s open: %r", file));
			exit;
		}
		while((n := sys->read(fd, b, len b)) > 0)
			;
		if(n < 0){
			bad(sys->sprint("%s read: %r", file));
			exit;
		}
	}
}
