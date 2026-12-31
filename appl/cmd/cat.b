implement Cat;

include "sys.m";
	sys: Sys;

include "draw.m";

include "parread.m";
	parread: Parread;

Cat: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

stdout: ref Sys->FD;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stdout = sys->fildes(1);
	args = tl args;
	if(args == nil)
		args = "-" :: nil;
	for(; args != nil; args = tl args){
		file := hd args;
		if(file != "-"){
			fd := sys->open(file, Sys->OREAD);
			if(fd == nil){
				sys->fprint(sys->fildes(2), "cat: cannot open %s: %r\n", file);
				raise "fail:bad open";
			}
			cat(fd, file);
		}else
			cat(sys->fildes(0), "<stdin>");
	}
}

cat(fd: ref Sys->FD, file: string)
{
	buf := array[Sys->ATOMICIO] of byte;
	n := sys->read(fd, buf, len buf);
	if(n == len buf && file != "<stdin>") {
		if(sys->write(stdout, buf, n) < n) {
			sys->fprint(sys->fildes(2), "cat: write error: %r\n");
			raise "fail:write error";
		}
		catahead(fd, file, big n);
		n = sys->read(fd, buf, len buf);
	}
	for(; n > 0; n = sys->read(fd, buf, len buf))
		if(sys->write(stdout, buf, n) < n) {
			sys->fprint(sys->fildes(2), "cat: write error: %r\n");
			raise "fail:write error";
		}
	if(n < 0) {
		sys->fprint(sys->fildes(2), "cat: error reading %s: %r\n", file);
		raise "fail:read error";
	}
}

# A large file on a mount, from off, several reads in flight at once: one
# after another each waited a round trip for its 8K (15 MB at 20 ms was 45
# seconds).  It is written in the pieces it always was, and what is left, or
# all of it where this does not serve, is the caller's, from fd's offset.
catahead(fd: ref Sys->FD, file: string, off: big)
{
	parread = load Parread Parread->PATH;
	if(parread == nil)
		return;
	buf: array of byte;
	for(;;) {
		(size, ways) := parread->span(fd, off);
		if(size == 0)
			break;
		if(len buf < size)
			buf = array[size] of byte;
		(n, err) := parread->pread(fd, buf[0:size], off, ways);
		for(i := 0; i < n; ) {
			m := n - i;
			if(m > Sys->ATOMICIO)
				m = Sys->ATOMICIO;
			if(sys->write(stdout, buf[i:], m) < m) {
				sys->fprint(sys->fildes(2), "cat: write error: %r\n");
				raise "fail:write error";
			}
			i += m;
		}
		off += big n;
		if(err != nil) {
			sys->fprint(sys->fildes(2), "cat: error reading %s: %s\n", file, err);
			raise "fail:read error";
		}
		if(n < size)
			break;
	}
	sys->seek(fd, off, Sys->SEEKSTART);
}
