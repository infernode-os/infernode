implement Arch;

include "sys.m";
	sys: Sys;
include "draw.m";
include "daytime.m";
	daytime : Daytime;
include "string.m";
	str : String;
include "bufio.m";
	bufio : Bufio;
	Iobuf : import bufio;
include "sh.m";
include "arch.m";

addp := 1;

buf := array[Sys->ATOMICIO] of byte;

init(bio: Bufio)
{
	sys = load Sys Sys->PATH;
	if(bio == nil)
		bufio = load Bufio Bufio->PATH;
	else
		bufio = bio;
	daytime = load Daytime Daytime->PATH;
	str = load String String->PATH;
}

addperms(p: int)
{
	addp = p;
}

openarch(file : string) : ref Archive
{
	pid := 0;
	canseek := 1;
	b := bufio->open(file, Bufio->OREAD);
	if (b == nil)
		return nil;
	if (b.getb() == 16r1f && ((c := b.getb()) == 16r8b || c == 16r9d)) {
		# spawn gunzip
		canseek = 0;
		(b, pid) = gunzipstream(file);
		if (b == nil)
			return nil;
	}
	else
		b.seek(big 0, Bufio->SEEKSTART);
	ar := ref Archive;
	ar.b = b;
	ar.nexthdr = big 0;
	ar.canseek = canseek;
	ar.pid = pid;
	ar.hdr = ref Ahdr;
	ar.hdr.d = ref Sys->Dir;
	return ar;
}

EOARCH : con "end of archive\n";
PREMEOARCH : con "premature end of archive";
NFLDS : con 6;

openarchgz(file : string) : (string, ref Sys->FD)
{
	ar := openarch(file);
	if (ar == nil || ar.canseek)
		return (nil, nil);
	(newfile, fd) := opentemp("wrap.gz");
	if (fd == nil)
		return (nil, nil);
	bout := bufio->fopen(fd, Bufio->OWRITE);
	if (bout == nil)
		return (nil, nil);
	while ((a := gethdr(ar)) != nil) {
		if (a.name != "/wrap" && !str->prefix("/wrap/", a.name))
			break;
		puthdr(bout, a.name, a.d);
		if (getfile(ar, bout, a.d.length) != nil)
			break;
	}
	closearch(ar);
	bout.puts(EOARCH);
	bout.flush();
	sys->seek(fd, big 0, Sys->SEEKSTART);
	return (newfile, fd);
}

gunzipstream(file : string) : (ref Iobuf, int)
{
	p := array[2] of ref Sys->FD;
	if (sys->pipe(p) < 0)
		return (nil, 0);
	fd := sys->open(file, Sys->OREAD);
	if (fd == nil)
		return (nil, 0);
	b := bufio->fopen(p[0], Bufio->OREAD);
	if (b == nil)
		return (nil, 0);
	c := chan of int;
	spawn gunzip(fd, p[1], c);
	pid := <- c;
	p[0] = p[1] = nil;
	if (pid < 0)
		return (nil, 0);
	return (b, pid);
}

GUNZIP : con "/dis/gunzip.dis";

gunzip(stdin : ref Sys->FD, stdout : ref Sys->FD, c : chan of int)
{
	pid := sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	sys->dup(stdin.fd, 0);
	sys->dup(stdout.fd, 1);
	stdin = stdout = nil;
	cmd := load Command GUNZIP;
	if (cmd == nil) {
		c <-= -1;
		return;
	}
	c <-= pid;
	cmd->init(nil, GUNZIP :: nil);
}

closearch(ar : ref Archive)
{
	if (ar.pid != 0) {
		fd := sys->open("#p/" + string ar.pid + "/ctl", sys->OWRITE);
		if (fd != nil)
			sys->fprint(fd, "killgrp");
	}
	ar.b.close();
	ar.b = nil;
}

gethdr(ar : ref Archive) : ref Ahdr
{
	a := ar.hdr;
	b := ar.b;
	m := b.offset();
	n := ar.nexthdr;
	if (m != n) {
		if (ar.canseek)
			b.seek(n, Bufio->SEEKSTART);
		else if (m > n) {
			ar.err = sys->sprint("bad offset in archive: %bd past %bd", m, n);
			return nil;
		}
		else if (drain(ar, n-m) < 0)
			return nil;
	}
	if ((s := b.gets('\n')) == nil){
		ar.err = PREMEOARCH;
		return nil;
	}
	if (s == EOARCH)
		return nil;
	fs := str->unquoted(s);
	if(len fs != NFLDS) {
		ar.err = "wrong number of fields in file header";
		return nil;
	}
	e1, e2, e3 : string;
	a.name = clean(hd fs);				fs = tl fs;
	(a.d.mode, e1) = str->toint(hd fs, 8);		fs = tl fs;
	a.d.uid = hd fs;						fs = tl fs;
	a.d.gid = hd fs;						fs = tl fs;
	(a.d.mtime, e2) = str->toint(hd fs, 10);	fs = tl fs;
	(a.d.length, e3) = str->tobig(hd fs, 10);
	if (a.name == nil) {
		ar.err = "bad file name in archive";
		return nil;
	}
	if (e1 != nil || e2 != nil || e3 != nil || a.d.length < big 0) {
		ar.err = "bad number in file header";
		return nil;
	}
	if (a.d.mode & Sys->DMDIR)
		a.d.length = big 0;
	ar.nexthdr = b.offset()+a.d.length;
	return a;
}

# a name in a package as a path below the root it is installed in, or nil if
# it is one that would lead out of it
clean(s : string) : string
{
	(nil, els) := sys->tokenize(s, "/");
	r := "";
	for (; els != nil; els = tl els) {
		e := hd els;
		if (e == "..")
			return nil;
		if (e != ".")
			r += "/" + e;
	}
	if (r == "" && s != nil)
		return "/";
	return r;
}

getfile(ar : ref Archive, bout : ref Bufio->Iobuf, n : big) : string
{
	err: string;
	bin := ar.b;
	while (n > big 0) {
		m := len buf;
		if (n < big m)
			m = int n;
		p := bin.read(buf, m);
		if (p != m)
			return PREMEOARCH;
		if (err == nil && bout.write(buf, m) != m)
			err = sys->sprint("cannot write: %r");
		n -= big m;
	}
	return err;	
}

puthdr(b : ref Iobuf, name : string, d : ref Sys->Dir)
{
	mode := d.mode;
	if(addp){
		mode |= 8r664;
		if(mode & Sys->DMDIR || mode & 8r111)
			mode |= 8r111;
	}
	b.puts(sys->sprint("%q %uo %q %q %ud %bd\n", name, mode, d.uid, d.gid, d.mtime, d.length));
}

putstring(b : ref Iobuf, s : string)
{
	b.puts(s);
}

# the file's header has gone out and says n bytes: n bytes follow it, whatever
# has become of the file
putfile(b : ref Iobuf, f : string, n : big) : string
{
	err : string;
	i := big 0;
	fd := sys->open(f, Sys->OREAD);
	if (fd == nil)
		err = sys->sprint("cannot open %s: %r", f);
	while (fd != nil && i < n) {
		m := len buf;
		if (n-i < big m)
			m = int (n-i);
		m = sys->read(fd, buf, m);
		if (m < 0)
			err = sys->sprint("cannot read %s: %r", f);
		if (m <= 0)
			break;
		if (b.write(buf, m) != m)
			return sys->sprint("%s: cannot write: %r", f);
		i += big m;
	}
	if (i == n) {
		if (fd != nil && sys->read(fd, buf, 1) > 0)
			err = sys->sprint("%s: has grown: only its first %bd bytes written", f, n);
		return err;
	}
	if (err == nil)
		err = sys->sprint("%s: %bd bytes read: should be %bd", f, i, n);
	buf[0:] = array[len buf] of { * => byte 0 };
	while (i < n) {
		m := len buf;
		if (n-i < big m)
			m = int (n-i);
		if (b.write(buf, m) != m)
			return sys->sprint("%s: cannot write: %r", f);
		i += big m;
	}
	return err;
}

putend(b : ref Iobuf)
{
	b.puts(EOARCH);
	b.flush();
}

drain(ar : ref Archive, n : big) : int
{
	while (n > big 0) {
		m := len buf;
		if (n < big m)
			m = int n;
		p := ar.b.read(buf, m);
		if (p != m){
			ar.err = PREMEOARCH;
			return -1;
		}
		n -= big m;
	}
	return 0;	
}

opentemp(prefix: string): (string, ref Sys->FD)
{
	for(i := 0; i < 100; i++) {
		name := sys->sprint("/tmp/%s.%ud.%d.%d", prefix, daytime->now(), sys->pctl(0, nil), i);
		# would use ORCLOSE here but it messes up under Nt
		fd := sys->create(name, Sys->ORDWR|Sys->OEXCL, 8r600);
		if(fd != nil)
			return (name, fd);
	}
	return (nil, nil);
}
