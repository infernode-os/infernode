implement Cptree;

include "sys.m";
	sys: Sys;
include "draw.m";
include "readdir.m";
	readdir: Readdir;
include "cptree.m";

init()
{
	sys = load Sys Sys->PATH;
	readdir = load Readdir Readdir->PATH;
}

Context: adt {
	progressch: chan of string;
	warningch: chan of (string, chan of int);
	finishedch: chan of string;
	made: ref Sys->Dir;	# the top of the copy: what is copied may hold it
};

# recursively copy file/directory f into directory d;
# the name remains the same.
copyproc(f, d: string, progressch: chan of string,
		warningch: chan of (string, chan of int),
		finishedch: chan of string)
{
	ctxt := ref Context(progressch, warningch, finishedch, nil);
	(fok, fstat) := sys->stat(f);
	if (fok == -1)
		error(ctxt, sys->sprint("cannot stat '%s': %r", f));
	(dok, dstat) := sys->stat(d);
	if (dok == -1)
		error(ctxt, sys->sprint("cannot stat '%s': %r", d));
	if ((dstat.mode & Sys->DMDIR) == 0)
		error(ctxt, sys->sprint("'%s' is not a directory", d));
	if (samefile(fstat, dstat))
		error(ctxt, sys->sprint("'%s' and '%s' are identical", f, d));

	c := d + "/" + fname(f);
	(cok, cstat) := sys->stat(c);
	if (cok == 0)
		error(ctxt, sys->sprint("'%s' already exists", c));
	rcopy(ctxt, f, ref fstat, c, nil);
	finishedch <-= nil;
}

# above is the directories src is in, back to the one named: one of them
# met again is a loop
rcopy(ctxt: ref Context, src: string, srcstat: ref Sys->Dir, dst: string,
	above: list of ref Sys->Dir)
{
	omode := Sys->OWRITE;
	perm := srcstat.mode;
	if (perm & Sys->DMDIR) {
		omode = Sys->OREAD;
		perm |= 8r300;
	}

	dstfd := sys->create(dst, omode, perm);
	if (dstfd == nil) {
		warning(ctxt, sys->sprint("cannot create '%s': %r", dst));
		return;
	}
	if (srcstat.mode & Sys->DMDIR) {
		if (ctxt.made == nil) {
			(mok, d) := sys->fstat(dstfd);
			if (mok != -1)
				ctxt.made = ref d;
		}
		above = srcstat :: above;
		(entries, n) := readdir->init(src, Readdir->NAME | Readdir->COMPACT);
		if (n == -1)
			warning(ctxt, sys->sprint("cannot read dir '%s': %r", src));
		for (i := 0; i < len entries; i++) {
			e := entries[i];
			path := src + "/" + e.name;
			if (e.mode & Sys->DMDIR) {
				if (ctxt.made != nil && samefile(*e, *ctxt.made)) {
					warning(ctxt, sys->sprint("cannot copy '%s' into itself", path));
					continue;
				}
				if (isin(e, above)) {
					warning(ctxt, sys->sprint("'%s': directory loop found", path));
					continue;
				}
			}
			rcopy(ctxt, path, e, dst + "/" + e.name, above);
		}
		if (perm != srcstat.mode) {
			(ok, nil) := sys->fstat(dstfd);
			if (ok != -1) {
				dststat := sys->nulldir;
				dststat.mode = srcstat.mode;
				sys->fwstat(dstfd, dststat);
			}
		}
	} else {
		srcfd := sys->open(src, Sys->OREAD);
		if (srcfd == nil) {
			e := sys->sprint("cannot open '%s': %r", src);
			sys->remove(dst);
			warning(ctxt, e);
			return;
		}
		ctxt.progressch <-= "copying " + src;
		buf := array[Sys->ATOMICIO] of byte;
		while ((n := sys->read(srcfd, buf, len buf)) > 0) {
			if (sys->write(dstfd, buf, n) != n) {
				e := sys->sprint("error writing '%s': %r", dst);
				sys->remove(dst);
				warning(ctxt, e);
				return;
			}
		}
		if (n == -1) {
			e := sys->sprint("error reading '%s': %r", src);
			sys->remove(dst);
			warning(ctxt, e);
			return;
		}
	}
}

samefile(d1, d2: Sys->Dir): int
{
	return d1.dtype == d2.dtype && d1.dev == d2.dev && d1.qid.path == d2.qid.path;
}

isin(d: ref Sys->Dir, l: list of ref Sys->Dir): int
{
	for (; l != nil; l = tl l)
		if (samefile(*d, *hd l))
			return 1;
	return 0;
}

warning(ctxt: ref Context, msg: string)
{
	r := chan of int;
	ctxt.warningch <-= (msg, r);
	if (!<-r)
		exit;
}

error(ctxt: ref Context, msg: string)
{
	ctxt.finishedch <-= msg;
	exit;
}

fname(f: string): string
{
	f = cleanname(f);
	for (i := len f - 1; i >= 0; i--)
		if (f[i] == '/')
			break;
	return f[i+1:];
}

cleanname(s: string): string
{
	t := "";
	i := 0;
	while (i < len s)
		if ((t[len t] = s[i++]) == '/')
			while (i < len s && s[i] == '/')
				i++;
	if (len t > 1 && t[len t - 1] == '/')
		t = t[0:len t - 1];
	return t;
}
