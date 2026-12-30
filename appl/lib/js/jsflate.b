#
# jsflate.b - CompressionStream and DecompressionStream's work (streams.js),
# done by filter(2)'s deflate and inflate.  Included by js.b.
#
# N.flate("open", format, 0 or 1 to compress): a number for it.
# N.flate("put", n, bytes): what comes of them, bytes.
# N.flate("end", n): the rest.
# N.flate("error", n): what was wrong after what was given, or null.
# N.flate("drop", n): given up.
# A string is why it cannot be.  One is a filter process, which ends with
# the page if the page leaves it.
#

Flate: adt {
	c:	chan of ref Filter->Rq;
	need:	ref Filter->Rq.Fill;	# the filter waits for bytes
	over:	int;			# it has given all there is
	err:	string;			# what is wrong with the rest
};
flates:	list of (int, ref Flate);
nflates := 0;

flating(id: int): ref Flate
{
	for(l := flates; l != nil; l = tl l)
		if((hd l).t0 == id)
			return (hd l).t1;
	return nil;
}
unflate(id: int)
{
	r: list of (int, ref Flate);
	for(l := flates; l != nil; l = tl l)
		if((hd l).t0 != id)
			r = hd l :: r;
	flates = r;
}

# b given to the filter, nil the end of it: what came out, or why not
flateput(f: ref Flate, b: array of byte): (array of byte, string)
{
	r := array[len b + 1024] of byte;
	n := off := 0;
	for(;;) {
		if(f.need != nil) {
			if(b != nil && off >= len b)
				return (r[0:n], nil);
			q := f.need;
			f.need = nil;
			k := 0;
			if(b != nil) {
				k = len b - off;
				if(k > len q.buf)
					k = len q.buf;
				q.buf[0:] = b[off:off+k];
				off += k;
			}
			q.reply <-= k;
		}
		if(f.over) {
			if(b != nil && len b > off)
				f.err = "Junk found after end of compressed data.";
			return (r[0:n], nil);
		}
		pick q := <-f.c {
		Fill =>
			f.need = q;
		Result =>
			if(n + len q.buf > len r) {
				nr := array[2 * (n + len q.buf)] of byte;
				nr[0:] = r[0:n];
				r = nr;
			}
			r[n:] = q.buf;
			n += len q.buf;
			q.reply <-= 0;
		Finished =>
			f.over = 1;
			if(len q.buf != 0)
				f.err = "Junk found after end of compressed data.";
		Error =>
			f.over = 1;
			if(b == nil)
				return (nil, "Compressed input was truncated.");
			return (nil, "The compressed data was not valid: " + q.e + ".");
		}
	}
}

dn_flate(nil: V, a, n: int, nil: V, nil: int): V
{
	id := toint32(arg(a, n, 1));
	case jsarg(a, n, 0) {
	"open" =>
		m := inflate;
		if(toint32(arg(a, n, 2)))
			m = deflate;
		if(m == nil)
			return null;
		how := "";
		case jsarg(a, n, 1) {
		"gzip" =>	how = "h";
		"deflate" =>	how = "z";
		}
		f := ref Flate(m->start(how), nil, 0, nil);
		id = ++nflates;
		flates = (id, f) :: flates;
		return inum(id);
	"put" =>
		f := flating(id);
		if(f == nil)
			return null;
		b := bytesarg(arg(a, n, 2));
		if(len b == 0)
			return u8array(array[0] of byte);
		(r, e) := flateput(f, b);
		if(e != nil) {
			unflate(id);
			return strv(e);
		}
		return u8array(r);
	"end" =>
		f := flating(id);
		if(f == nil)
			return null;
		(r, e) := flateput(f, nil);
		if(e != nil) {
			unflate(id);
			return strv(e);
		}
		return u8array(r);
	"error" =>
		f := flating(id);
		if(f == nil || f.err == nil)
			return null;
		unflate(id);
		return strv(f.err);
	"drop" =>
		f := flating(id);
		if(f != nil && f.need != nil)
			f.need.reply <-= -1;
		unflate(id);
	}
	return null;
}
