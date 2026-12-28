implement Serialfar;

#
# A serial line, /chan/eia0 and /chan/eia0ctl, with a board at its far end
# that waits for "go", answers "ok" and serves a directory over it, as
# rdbgsrv(8) expects.  Not a test: tests/host/rdbgsrv_test.sh uses it.
#
#	serialfar dir [noise]		noise comes on the line before the ok
#

include "sys.m";
	sys: Sys;

include "draw.m";

Serialfar: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	args = tl args;
	dir := hd args;
	noise := "";
	if(tl args != nil)
		noise = hd tl args;
	sys->bind("#s", "/chan", Sys->MBEFORE|Sys->MCREATE);
	data := sys->file2chan("/chan", "eia0");
	ctl := sys->file2chan("/chan", "eia0ctl");
	p := array[2] of ref Sys->FD;
	if(data == nil || ctl == nil || sys->pipe(p) < 0){
		sys->fprint(sys->fildes(2), "serialfar: %r\n");
		raise "fail:setup";
	}
	spawn line(data, ctl, p[1]);
	spawn board(p[0], dir, noise);
}

board(fd: ref Sys->FD, dir, noise: string)
{
	b := array[2] of byte;
	if(sys->readn(fd, b, 2) != 2 || string b != "go")
		return;
	sys->fprint(fd, "%sok", noise);
	sys->export(fd, dir, Sys->EXPWAIT);
}

# what the board sends waits here for its reader, in whatever pieces
line(data, ctl: ref Sys->FileIO, fd: ref Sys->FD)
{
	in := array[0] of byte;
	waiting: Sys->Rread;
	want := 0;
	from := chan of array of byte;
	spawn reader(fd, from);
	for(;;){
		alt {
		(nil, n, nil, r) := <-data.read =>
			waiting = r;	# nil when the reader has gone
			want = n;
		(nil, d, nil, w) := <-data.write =>
			if(w != nil){
				sys->write(fd, d, len d);
				w <-= (len d, nil);
			}
		(nil, nil, nil, r) := <-ctl.read =>
			if(r != nil)
				r <-= (nil, nil);
		(nil, d, nil, w) := <-ctl.write =>
			if(w != nil)
				w <-= (len d, nil);
		b := <-from =>
			if(b == nil)
				return;
			n := array[len in+len b] of byte;
			n[0:] = in;
			n[len in:] = b;
			in = n;
		}
		if(waiting != nil && len in > 0){
			if(want > len in)
				want = len in;
			waiting <-= (in[0:want], nil);
			in = in[want:];
			waiting = nil;
		}
	}
}

reader(fd: ref Sys->FD, out: chan of array of byte)
{
	for(;;){
		b := array[Sys->ATOMICIO] of byte;
		n := sys->read(fd, b, len b);
		if(n <= 0){
			out <-= nil;
			return;
		}
		out <-= b[0:n];
	}
}
