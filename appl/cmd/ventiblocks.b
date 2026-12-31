implement Ventiblocks;

#
# ventiblocks - list and check the blocks of a venti data file
# (ventiblocks(8)).  The format is ventisrv's, which is the only other
# reader of it: a block is a Dhdr and its bytes, or an Fhdr, the
# headers of up to 255 blocks and those blocks deflated together.
# tests/host/ventiblocks_test.sh holds the two to one format.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "keyring.m";
	kr: Keyring;
include "filter.m";
	inflate: Filter;
include "venti.m";

Ventiblocks: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Scoresize:	con Venti->Scoresize;
Dhdrmagic:	con big 16r2f9d8384;
Fhdrmagic:	con big 16r78c66384;
Dhdrsize:	con 4+Scoresize+1+2+4;	# magic score type size conntime
Fhdrsize:	con 4+1+2;		# magic count size
Fbhdrsize:	con Scoresize+1+2+4;	# score type size conntime
Maxlump:	con Venti->Maxlumpsize;

# what a sealed block begins with (venti(2), "Sealed blocks")
sealmagic := array[] of {byte 'v', byte 's', byte 'e', byte 'a', byte 'l', byte '1', byte 16rf5, byte '\n'};
Sealidsize:	con Venti->Sealidsize;
Sealsize:	con Venti->Sealsize;

in:	ref Sys->FD;
out:	ref Iobuf;
stderr:	ref Sys->FD;
offset := big 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	kr = load Keyring Keyring->PATH;
	inflate = load Filter Filter->INFLATEPATH;
	arg := load Arg Arg->PATH;
	if(bufio == nil || kr == nil || inflate == nil || arg == nil)
		fail("load", sprint("cannot load a module: %r"));
	inflate->init();

	arg->init(args);
	arg->setusage("ventiblocks [-o offset] [file]");
	while((c := arg->opt()) != 0)
		case c {
		'o' =>
			s := arg->earg();
			if(!isnumber(s))
				arg->usage();
			offset = big s;
		* =>
			arg->usage();
		}
	args = arg->argv();
	if(len args > 1)
		arg->usage();
	in = sys->fildes(0);
	if(args != nil) {
		in = sys->open(hd args, Sys->OREAD);
		if(in == nil)
			fail("open", sprint("%s: %r", hd args));
	}
	if(offset != big 0 && sys->seek(in, offset, Sys->SEEKSTART) != offset)
		fail("seek", sprint("cannot start at %bd: %r", offset));
	out = bufio->fopen(sys->fildes(1), Sys->OWRITE);

	hdr := array[Dhdrsize] of byte;
	for(;;) {
		n := readn(hdr, 4);
		if(n == 0)
			break;
		if(n < 4)
			stop("short", "ends inside a block's header");
		case get32(hdr, 0) {
		Dhdrmagic =>
			if(readn(hdr[4:], Dhdrsize-4) != Dhdrsize-4)
				stop("short", "ends inside a block's header");
			one(hdr);
		Fhdrmagic =>
			if(readn(hdr[4:], Fhdrsize-4) != Fhdrsize-4)
				stop("short", "ends inside a block's header");
			several(int hdr[4], get16(hdr, 5));
		* =>
			stop("bad", "no block begins here");
		}
	}
	flush();
}

# a block stored as it is
one(hdr: array of byte)
{
	o := 4;
	score := hdr[o:o+Scoresize];
	o += Scoresize;
	dtype := int hdr[o++];
	size := get16(hdr, o);
	o += 2;
	time := get32(hdr, o);
	if(size > Maxlump)
		stop("bad", sprint("a block of %d bytes", size));
	d := array[size] of byte;
	if(readn(d, size) != size)
		stop("short", "ends inside a block");
	if(!eq(hash(d), score))
		stop("bad", "a block is not what its score says");
	next := offset + big (Dhdrsize+size);
	line(next, dtype, size, score, time, d);
	offset = next;
}

# nb blocks deflated together into dsize bytes
several(nb, dsize: int)
{
	if(nb == 0)
		stop("bad", "a group of no blocks");
	h := array[nb*Fbhdrsize] of byte;
	if(readn(h, len h) != len h)
		stop("short", "ends inside a block's header");
	z := array[dsize] of byte;
	if(readn(z, dsize) != dsize)
		stop("short", "ends inside a block");
	total := 0;
	for(i := 0; i < nb; i++) {
		size := get16(h, i*Fbhdrsize+Scoresize+1);
		if(size > Maxlump)
			stop("bad", sprint("a block of %d bytes", size));
		total += size;
	}
	d := array[total] of byte;
	if((err := decompress(z, d)) != nil)
		stop("bad", "compressed blocks: " + err);
	next := offset + big (Fhdrsize+len h+dsize);
	at := 0;
	for(i = 0; i < nb; i++) {
		o := i*Fbhdrsize;
		score := h[o:o+Scoresize];
		o += Scoresize;
		dtype := int h[o++];
		size := get16(h, o);
		o += 2;
		time := get32(h, o);
		b := d[at:at+size];
		at += size;
		if(!eq(hash(b), score))
			stop("bad", "a block is not what its score says");
		line(next, dtype, size, score, time, b);
	}
	offset = next;
}

line(next: big, dtype, size: int, score: array of byte, time: big, d: array of byte)
{
	key := "-";
	if(len d > Sealsize && eq(d[0:len sealmagic], sealmagic))
		key = hex(d[len sealmagic:len sealmagic+Sealidsize]);
	if(out.puts(sprint("%bd %bd %d %d %s %bd %s\n", offset, next, dtype, size, hex(score), time, key)) < 0)
		fail("write", sprint("write: %r"));
}

flush()
{
	if(out.flush() < 0)
		fail("write", sprint("write: %r"));
}

# the inflate of ventisrv's decompress
decompress(src, dst: array of byte): string
{
	rqc := inflate->start("");
	<-rqc;
	for(;;) {
		pick r := <-rqc {
		Fill =>
			n := len src;
			if(len r.buf < n)
				n = len r.buf;
			r.buf[:] = src[:n];
			src = src[n:];
			r.reply <-= n;
		Result =>
			if(len r.buf > len dst) {
				r.reply <-= -1;
				return "more than their sizes say";
			}
			dst[:] = r.buf;
			dst = dst[len r.buf:];
			r.reply <-= 0;
		Finished =>
			if(len r.buf != 0)
				return "bytes left over";
			if(len dst != 0)
				return "less than their sizes say";
			return nil;
		Error =>
			return r.e;
		}
	}
}

# n bytes, or as many as there are before the end
readn(d: array of byte, n: int): int
{
	have := 0;
	while(have < n) {
		r := sys->read(in, d[have:], n-have);
		if(r < 0)
			fail("read", sprint("read: %r"));
		if(r == 0)
			break;
		have += r;
	}
	return have;
}

hash(d: array of byte): array of byte
{
	r := array[kr->SHA384dlen] of byte;
	kr->sha384(d, len d, r, nil);
	return r;
}

eq(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

hex(d: array of byte): string
{
	s := "";
	for(i := 0; i < len d; i++)
		s += sprint("%.2ux", int d[i]);
	return s;
}

isnumber(s: string): int
{
	if(s == nil || len s > 18)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

get16(d: array of byte, i: int): int
{
	return (int d[i]<<8) | int d[i+1];
}

get32(d: array of byte, i: int): big
{
	return (big d[i]<<24) | (big d[i+1]<<16) | (big d[i+2]<<8) | big d[i+3];
}

# the blocks before this one are listed; then say where it stopped
stop(status, why: string)
{
	flush();
	sys->fprint(stderr, "ventiblocks: at %bd: %s\n", offset, why);
	raise "fail:" + status;
}

fail(status, why: string)
{
	sys->fprint(stderr, "ventiblocks: %s\n", why);
	raise "fail:" + status;
}
