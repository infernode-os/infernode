implement Fcp;

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "readdir.m";
	readdir: Readdir;

Fcp: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;
errors := 0;


File: adt {
	src, dst:	ref Sys->FD;
	sname, dname:	string;
	length:	big;
	bad:	int;		# a read or write of it has failed
};
fdc: chan of ref File;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);

	arg := load Arg Arg->PATH;
	if (arg == nil) {
		sys->fprint(stderr, "fcp: cannot load %s: %r\n", Arg->PATH);
		raise "fail:bad module";
	}
	recursive := 0;
	nreaders := nwriters := 8;
	arg->init(argv);
	arg->setusage("\tfcp [-r] [-R nproc] [-W nproc] src target\n\tfcp [-r] [-R nproc] [-W nproc] src ... directory");
	while ((opt := arg->opt()) != 0) {
		case opt {
		'R' =>
			nreaders = int arg->earg();
		'W' =>
			nwriters = int arg->earg();
		'r' =>
			recursive = 1;
		* =>
			arg->usage();
		}
	}
	if(nreaders < 1 || nwriters < 1)
		arg->usage();
	argv = arg->argv();
	argc := len argv;
	if (argc < 2)
		arg->usage();
	arg = nil;

	dst: string;
	for (t := argv; t != nil; t = tl t)
		dst = hd t;

	(ok, dir) := sys->stat(dst);
	todir := (ok != -1 && (dir.mode & Sys->DMDIR));
	if (argc > 2 && !todir) {
		sys->fprint(stderr, "fcp: %s  not a directory\n", dst);
		raise "fail:error";
	}
	done := chan of int;
	if(nreaders > 1 || nwriters > 1){
		fdc = chan of ref File;
		spawn mstream(fdc, done, Sys->ATOMICIO, nreaders, nwriters);
	}
	if (recursive)
		cpdir(argv, dst);
	else {
		for (; tl argv != nil; argv = tl argv) {
			if (todir)
				cp(hd argv, dst, basename(hd argv));
			else
				cp(hd argv, dst, nil);
		}
	}
	if(fdc != nil){
		fdc <-= nil;
		errors += <-done;	# all of it is written, or was not
	}
	if (errors)
		raise "fail:error";
}

basename(s: string): string
{
	for ((nil, ls) := sys->tokenize(s, "/"); ls != nil; ls = tl ls)
		s = hd ls;
	return s;
}

cp(src, dst: string, newname: string)
{
	ok: int;
	ds, dd: Sys->Dir;

	if (newname != nil)
		dst += "/" + newname;
	(ok, ds) = sys->stat(src);
	if (ok < 0) {
		warning(sys->sprint("%s: %r", src));
		return;
	}
	if (ds.mode & Sys->DMDIR) {
		warning(src + " is a directory");
		return;
	}
	(ok, dd) = sys->stat(dst);
	if (ok != -1 && samefile(ds, dd)) {
		warning(src + " and " + dst + " are the same file");
		return;
	}
	sfd := sys->open(src, sys->OREAD);
	if (sfd == nil) {
		warning(sys->sprint("cannot open %s: %r", src));
		return;
	}
	dfd := sys->create(dst, sys->OWRITE, ds.mode);
	if (dfd == nil) {
		warning(sys->sprint("cannot create %s: %r", dst));
		return;
	}
	copy(sfd, dfd, src, dst);
}

mkdir(d: string, mode: int): int
{
	dfd := sys->create(d, sys->OREAD, sys->DMDIR | mode);
	if (dfd == nil) {
		warning(sys->sprint("cannot make directory %s: %r", d));
		return -1;
	}
	return 0;
}

copy(sfd, dfd: ref Sys->FD, src, dst: string): int
{
	if(fdc != nil){
		# what has no length (a device, a service) is read to its end
		(ok, d) := sys->fstat(sfd);
		if(ok != -1 && d.length > big 0){
			fdc <-= ref File(sfd, dfd, src, dst, d.length, 0);
			return 0;
		}
	}
	buf := array[Sys->ATOMICIO] of byte;
	for (;;) {
		r := sys->read(sfd, buf, Sys->ATOMICIO);
		if (r < 0) {
			warning(sys->sprint("error reading %s: %r", src));
			return -1;
		}
		if (r == 0)
			return 0;
		if (sys->write(dfd, buf, r) != r) {
			warning(sys->sprint("error writing %s: %r", dst));
			return -1;
		}
	}
}

cpdir(argv: list of string, dst: string)
{
	readdir = load Readdir Readdir->PATH;
	if (readdir == nil) {
		sys->fprint(stderr, "fcp: cannot load %s: %r\n", Readdir->PATH);
		raise "fail:bad module";
	}
	dexists := 0;
	(ok, dd) := sys->stat(dst);
	 # destination file exists
	if (ok != -1) {
		if ((dd.mode & Sys->DMDIR) == 0) {
			warning(dst + ": destination not a directory");
			return;
		}
		dexists = 1;
	}
	for (; tl argv != nil; argv = tl argv) {
		ds: Sys->Dir;
		src := hd argv;
		(ok, ds) = sys->stat(src);
		if (ok < 0) {
			warning(sys->sprint("can't stat %s: %r", src));
			continue;
		}
		if ((ds.mode & Sys->DMDIR) == 0) {
			cp(hd argv, dst, basename(hd argv));
		} else if (dexists) {
			if (samefile(ds, dd)) {
				warning("cannot copy " + src + " into itself");
				continue;
			}
			copytree(src, dst + "/" + basename(src), ds);
		} else {
			copytree(src, dst, ds);
		}
	}
}

copytree(src, dst: string, srcd: Sys->Dir)
{
	made = nil;
	copydir(src, dst, srcd, nil);
}

#
# above is the directories src is in, back to the one named: one of them
# met again is a loop.  The same directory in two places is not.
#
copydir(src, dst: string, srcd: Sys->Dir, above: list of ref Sys->Dir)
{
	(ok, nil) := sys->stat(dst);
	if(ok != -1){
		warning("cannot copy " + src + " onto another directory");
		return;
	}
	tmode := srcd.mode | 8r777;	# Fix for Nt
	dfd := sys->create(dst, Sys->OREAD, Sys->DMDIR | tmode);
	if(dfd == nil){
		warning(sys->sprint("cannot make directory %s: %r", dst));
		return;
	}
	if(made == nil){
		(rc, d) := sys->fstat(dfd);
		if(rc != -1)
			made = ref d;
	}
	above = ref srcd :: above;
	(entries, n) := readdir->init(src, Readdir->COMPACT);
	if(n < 0)
		warning(sys->sprint("error reading %s: %r", src));
	for(i := 0; i < n; i++){
		e := entries[i];
		path := src + "/" + e.name;
		if((e.mode & Sys->DMDIR) == 0)
			cp(path, dst, e.name);
		else if(made != nil && samefile(*e, *made))
			warning("cannot copy " + path + " into itself");
		else if(isin(e, above))
			warning(path + ": directory loop found");
		else
			copydir(path, dst + "/" + e.name, *e, above);
	}
	chmod(dst, srcd.mode);
}

# the version is left out: a file that is being written is the same file
samefile(d1: Sys->Dir, d2: Sys->Dir): int
{
	return d1.dtype == d2.dtype && d1.dev == d2.dev &&
		d1.qid.qtype == d2.qid.qtype && d1.qid.path == d2.qid.path;
}

# the top of the tree being made: what is copied may hold it
made: ref Sys->Dir;

isin(d: ref Sys->Dir, l: list of ref Sys->Dir): int
{
	for(; l != nil; l = tl l)
		if(samefile(*d, *hd l))
			return 1;
	return 0;
}

warning(e: string)
{
	sys->fprint(stderr, "fcp: %s\n", e);
	errors++;
}

chmod(s: string, mode: int): int
{
	(ok, d) := sys->stat(s);
	if (ok < 0)
		return -1;

	if(d.mode == mode)
		return 0;
	d = sys->nulldir;
	d.mode = mode;
	if (sys->wstat(s, d) < 0) {
		warning(sys->sprint("cannot wstat %s: %r", s));
		return -1;
	}
	return 0;
}

mstream(fdc: chan of ref File, done: chan of int, bufsize: int, nin, nout: int)
{
	inc := chan of (ref File, big, int);
	outc := chan of (ref File, big, array of byte);
	rdone := chan of int;
	wdone := chan of int;
	for(i := 0; i < nin; i++)
		spawn readproc(inc, outc, rdone);
	for(i = 0; i < nout; i++)
		spawn writeproc(outc, wdone);
	while((f := <-fdc) != nil){
		o := big 0;
		while((n := f.length - o) > big 0 && !f.bad){
			if(n > big bufsize)
				n = big bufsize;
			inc <-= (f, o, int n);
			o += n;
		}
	}
	nerr := 0;
	for(i = 0; i < nin; i++)
		inc <-= (nil, big 0, 0);
	for(i = 0; i < nin; i++)
		nerr += <-rdone;
	for(i = 0; i < nout; i++)
		outc <-= (nil, big 0, nil);
	for(i = 0; i < nout; i++)
		nerr += <-wdone;
	done <-= nerr;
}

# said once for a file, whose remaining blocks are not worth copying
fail(f: ref File, what, name: string): int
{
	e := sys->sprint("%r");
	if(f.bad)
		return 0;
	f.bad = 1;
	sys->fprint(stderr, "fcp: error %s %s: %s\n", what, name, e);
	return 1;
}

readproc(inc: chan of (ref File, big, int), outc: chan of (ref File, big, array of byte), done: chan of int)
{
	nerr := 0;
	while(((f, o, nb) := <-inc).t0 != nil){
		# a read may give less than was asked for
		while(nb > 0){
			buf := array[nb] of byte;
			n := sys->pread(f.src, buf, nb, o);
			if(n < 0)
				nerr += fail(f, "reading", f.sname);
			if(n <= 0)
				break;
			outc <-= (f, o, buf[0:n]);
			o += big n;
			nb -= n;
		}
	}
	done <-= nerr;
}

writeproc(outc: chan of (ref File, big, array of byte), done: chan of int)
{
	nerr := 0;
	while(((f, o, buf) := <-outc).t0 != nil)
		if(sys->pwrite(f.dst, buf, len buf, o) != len buf)
			nerr += fail(f, "writing", f.dname);
	done <-= nerr;
}
