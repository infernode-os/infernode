implement Readfault;

#
# readfault file at name: serve /chan/name, the bytes of file up to at, where
# a read fails, as a disk's does at a bad block.  Not a test: used by
# tests/host/read_error_test.sh.
#

include "sys.m";
	sys: Sys;
include "draw.m";

Readfault: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(len args != 4){
		sys->fprint(sys->fildes(2), "usage: readfault file at name\n");
		raise "fail:usage";
	}
	args = tl args;
	fd := sys->open(hd args, Sys->OREAD);
	if(fd == nil)
		raise "fail:open";
	bad := int hd tl args;
	io := sys->file2chan("/chan", hd tl tl args);
	if(io == nil){
		sys->fprint(sys->fildes(2), "readfault: file2chan: %r\n");
		raise "fail:file2chan";
	}
	spawn serve(fd, bad, io);
}

serve(fd: ref Sys->FD, bad: int, io: ref Sys->FileIO)
{
	for(;;) alt{
	(off, n, nil, rc) := <-io.read =>
		if(rc == nil)
			break;
		if(off >= bad){
			rc <-= (nil, "bad block");
			break;
		}
		if(n > bad - off)
			n = bad - off;
		buf := array[n] of byte;
		if((n = sys->pread(fd, buf, n, big off)) < 0)
			n = 0;
		rc <-= (buf[0:n], nil);
	(nil, nil, nil, wc) := <-io.write =>
		if(wc != nil)
			wc <-= (0, "read only");
	}
}
