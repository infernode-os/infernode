implement Bufio;

include "sys.m";
	sys: Sys;

include "bufio.m";

include "parread.m";
	parread: Parread;

UTFself:	con 16r80;	# ascii and UTF sequences are the same (<)
Maxrune:	con 8;	# could probably be Sys->UTFmax
Bufsize:	con Sys->ATOMICIO;

Filler: adt
{
	iobuf:	ref Iobuf;
	fill:	BufioFill;
	next:	cyclic ref Filler;
};

fillers:	ref Filler;

create(filename: string, mode, perm: int): ref Iobuf
{
	if (sys == nil)
		sys = load Sys Sys->PATH;
	if ((fd := sys->create(filename, mode, perm)) == nil)
		return nil;
	return ref Iobuf(fd, array[Bufsize+Maxrune] of byte, 0, 0, 0, big 0, big 0, mode, mode);
}

open(filename: string, mode: int): ref Iobuf
{
	if (sys == nil)
		sys = load Sys Sys->PATH;
	if ((fd := sys->open(filename, mode)) == nil)
		return nil;
	return ref Iobuf(fd, array[Bufsize+Maxrune] of byte, 0, 0, 0, big 0, big 0, mode, mode);
}

fopen(fd: ref Sys->FD, mode: int): ref Iobuf
{
	if (sys == nil)
		sys = load Sys Sys->PATH;
	if ((filpos := sys->seek(fd, big 0, 1)) < big 0)
		filpos = big 0;
	# the descriptor may be another's too, who reads on from where this
	# left it (a command after this one, given the same input): no
	# further ahead than a buffer
	return ref Iobuf(fd, array[Bufsize+Maxrune] of byte, 0, 0, 0, filpos, filpos, mode, mode|Single);
}

sopen(input: string): ref Iobuf
{
	return aopen(array of byte input);
}

aopen(b: array of byte): ref Iobuf
{
	if (sys == nil)
		sys = load Sys Sys->PATH;
	return ref Iobuf(nil, b, 0, len b, 0, big 0, big 0, OREAD, OREAD);
}

cksys()
{
	if (sys == nil)
		sys = load Sys Sys->PATH;
}

# In an Iobuf's mode, until the next flush says so: a write has failed,
# though all that is left to write may go; and a read has, which gets
# gives as it does the end of the file.
Lost: con 16r100;
Unread: con 16r200;
# For as long as it is open, not to be read ahead (readahead); and since
# the last seek out of the buffer one full buffer has been read to its
# end, and two.
Single: con 16r400;
Once: con 16r800;
Twice: con 16r1000;
Flags: con Lost|Unread|Single|Once|Twice;

readchunk(b: ref Iobuf): int
{
	if (b.fd == nil){
		if ((f := filler(b)) != nil){
			if ((n := f.fill->fill(b)) == EOF)
				nofill(b);
			return n;
		}
		return EOF;
	}
	if (b.filpos != b.bufpos + big b.size) {
		s := b.bufpos + big b.size;
		if (sys->seek(b.fd, s, 0) != s) {
			b.mode |= Unread;
			return ERROR;
		}
		b.filpos = s;
	}
	if ((n := readahead(b)) != 0)
		return n;
	i := len b.buffer - b.size - 1;
	if(i > Bufsize)
		i = Bufsize;
	if ((i = sys->read(b.fd, b.buffer[b.size:], i)) <= 0) {
		if(i < 0) {
			b.mode |= Unread;
			return ERROR;
		}
		return EOF;
	}
	b.size += i;
	b.filpos += big i;
	return i;
}

#
# The next of a large file on a mount being read from one end to the
# other, several reads in flight at once into a buffer that holds them:
# one after another each waited a round trip for its 8K.  Only a buffer
# opened to read alone, and once two full buffers in a row have been read
# to the end: who reads a line or two, or seeks about in a file for a
# little here and there, is given 8K as before.  0 where it does not serve, and the
# caller reads as it always has.
#
readahead(b: ref Iobuf): int
{
	if (b.mode != (OREAD|Once|Twice))
		return 0;
	if (parread == nil && (parread = load Parread Parread->PATH) == nil) {
		b.mode |= Single;
		return 0;
	}
	(size, ways) := parread->span(b.fd, b.filpos);
	if (size == 0) {
		b.mode |= Single;
		return 0;
	}
	if (len b.buffer < b.size + size + 1) {
		{
			buf := array[b.size + size + Maxrune] of byte;
			buf[0:] = b.buffer[0:b.size];
			b.buffer = buf;
		} exception {
		"out of memory*" =>
			b.mode |= Single;
			return 0;
		}
	}
	(n, nil) := parread->pread(b.fd, b.buffer[b.size:b.size+size], b.filpos, ways);
	# an error is found again, and told, by the read after what came
	if (n == 0) {
		b.mode |= Single;
		return 0;
	}
	b.size += n;
	b.filpos += big n;
	sys->seek(b.fd, b.filpos, Sys->SEEKSTART);
	return n;
}

writechunk(b: ref Iobuf): int
{
	err := (b.fd == nil);
	if (b.filpos != b.bufpos) {
		if (sys->seek(b.fd, b.bufpos, 0) != b.bufpos)
			err = 1;
		b.filpos = b.bufpos;
	}
	if ((size := b.size) > Bufsize)
		size = Bufsize;
	if (sys->write(b.fd, b.buffer, size) != size)
		err = 1;
	b.filpos += big size;
	b.size -= size;
	if (b.size) {
		b.dirty = 1;
		b.buffer[0:] = b.buffer[Bufsize:Bufsize+b.size];
	} else
		b.dirty = 0;
	b.bufpos += big size;
	b.index -= size;
	if(err){
		b.mode |= Lost;
		return ERROR;
	}
	return size;
}

Iobuf.close(b: self ref Iobuf)
{
	cksys();
	if (b.fd == nil) {
		nofill(b);
		return;
	}
	if (b.dirty)
		b.flush();
	b.fd = nil;
	b.buffer = nil;
}

Iobuf.flush(b: self ref Iobuf): int
{
	cksys();
	if (b.fd == nil)
		return ERROR;
	if (b.lastop == OREAD){
		b.bufpos = b.filpos;
		b.size = 0;
		b.index = 0;
		if (b.mode & Unread) {
			b.mode &= ~Unread;
			return ERROR;
		}
		return 0;
	}
	pos := b.bufpos + big b.index;	# not the end of the buffer, after a seek
	while (b.dirty)
		if (writechunk(b) < 0)
			break;
	if (b.mode & Lost) {
		b.mode &= ~Lost;
		if (!b.dirty) {
			b.bufpos = pos;
			b.size = 0;
			b.index = 0;
		}
		return ERROR;
	}
	b.bufpos = pos;
	b.size = 0;
	b.index = 0;
	return 0;
}

Iobuf.seek(b: self ref Iobuf, off: big, start: int): big
{
	cksys();
	npos: big;

	if (b.fd == nil){
		if(filler(b) != nil)
			return big ERROR;
	}
	case (start) {
	0 =>	# absolute address
		npos = off;
	1 =>	# offset from current location
		npos = b.bufpos + big b.index + off;
		off = npos;
		start = Sys->SEEKSTART;
	2 =>	# offset from EOF
		npos = big -1;
		if (b.fd == nil)
			npos = b.bufpos + big b.size + off;
	* =>	return big ERROR;
	}
	if (b.bufpos <= npos && npos < b.bufpos + big b.size
	|| b.fd == nil && npos == b.bufpos + big b.size) {
		b.index = int(npos - b.bufpos);
		return npos;
	}
	if (b.fd == nil || b.dirty && b.flush() < 0)
		return big ERROR;
	if ((s := sys->seek(b.fd, off, start)) < big 0)
		return big ERROR;	# the place, and what is buffered, are as they were
	b.mode &= ~(Once|Twice);
	b.size = 0;
	b.index = 0;
	b.bufpos = b.filpos = s;
	return s;
}

Iobuf.offset(b: self ref Iobuf): big
{
	cksys();
	return b.bufpos + big b.index;
}

# last operation was a write: read from where it is
write2read(b: ref Iobuf): int
{
	if (b.dirty && b.flush() < 0)
		return ERROR;
	b.bufpos += big b.index;
	b.index = 0;
	b.size = 0;
	b.lastop = OREAD;
	return 0;
}

# more to follow what of the buffer is not yet read, which is moved to its
# start.  A buffer that is all there is (aopen) is the caller's and is left
# as it is.
more(b: ref Iobuf): int
{
	if (b.fd == nil && filler(b) == nil)
		return EOF;
	if (b.size >= Bufsize) {
		if (b.mode & Once)
			b.mode |= Twice;
		b.mode |= Once;
	}
	b.buffer[0:] = b.buffer[b.index:b.size];
	b.bufpos += big b.index;
	b.size -= b.index;
	b.index = 0;
	return readchunk(b);
}

Iobuf.read(b: self ref Iobuf, buf: array of byte, n: int): int
{
	cksys();
	if ((b.mode&~Flags) == OWRITE)
		return ERROR;
	if (b.lastop != OREAD && write2read(b) < 0)
		return ERROR;
	k := 0;
	while (k < n) {
		if ((m := b.size - b.index) == 0) {
			if ((r := more(b)) < 0) {
				if (r == EOF || k > 0)
					return k;
				return ERROR;
			}
			continue;
		}
		if (m > n - k)
			m = n - k;
		buf[k:] = b.buffer[b.index:b.index+m];
		b.index += m;
		k += m;
	}
	return n;
}

Iobuf.getb(b: self ref Iobuf): int
{
	cksys();
	if(b.lastop != OREAD){
		if((b.mode&~Flags) == OWRITE)
			return ERROR;
		if((r := write2read(b)) < 0)
			return r;
	}
	if (b.index == b.size && (r := more(b)) < 0)
		return r;
	return int b.buffer[b.index++];
}

Iobuf.ungetb(b: self ref Iobuf): int
{
	cksys();
	if(b.index == 0 || (b.mode&~Flags) == OWRITE || b.lastop != OREAD)
		return ERROR;
	b.index--;
	return 1;
}

Iobuf.getc(b: self ref Iobuf): int
{
	cksys();
	r, i, s:	int;

	if(b.lastop != OREAD){
		if((b.mode&~Flags) == OWRITE)
			return ERROR;
		if((r = write2read(b)) < 0)
			return r;
	}
	for(;;) {
		if(b.index < b.size) {
			r = int b.buffer[b.index];
			if(r < UTFself){
				b.index++;
				return r;
			}
			(r, i, s) = sys->byte2char(b.buffer[0:b.size], b.index);
			if (i != 0) {
				b.index += i;
				return r;
			}
		}
		if ((r = more(b)) < 0)
			return r;
	}
	# Not reached:
	return -1;
}

Iobuf.ungetc(b: self ref Iobuf): int
{
	cksys();
	if(b.index == 0 || (b.mode&~Flags) == OWRITE || b.lastop != OREAD)
		return ERROR;
	stop := b.index - Sys->UTFmax;
	if(stop < 0)
		stop = 0;
	buf := b.buffer[0:b.size];
	for(i := b.index-1; i >= stop; i--){
		(nil, n, s) := sys->byte2char(buf, i);
		if(s && i + n == b.index){
			b.index = i;
			return 1;
		}
	}
	b.index--;

	return 1;
}

# optimised when term < UTFself (common case)
tgets(b: ref Iobuf, t: int): string
{
	str: string;
	term := byte t;
	for(;;){
		start := b.index;
		end := start + sys->utfbytes(b.buffer[start:], b.size-start);
		buf := b.buffer;
		# XXX could speed up by adding extra byte to end of buffer and
		# placing a sentinel there (eliminate one test, perhaps 35% speedup).
		# (but not when we've been given the buffer externally)
		for(i := start; i < end; i++){
			if(buf[i] == term){
				i++;
				str += string buf[start:i];
				b.index = i;
				return str;
			}
		}
		str += string buf[start:i];
		if(i < b.size)
			b.buffer[0:] = buf[i:b.size];
		b.size -= i;
		b.bufpos += big i;
		b.index = 0;
		if(readchunk(b) < 0)
			break;
	}
	return str;
}
		
Iobuf.gets(b: self ref Iobuf, term: int): string
{
	cksys();
	i: int;

	if((b.mode&~Flags) == OWRITE)
		return nil;
	if(b.lastop != OREAD && write2read(b) < 0)
		return nil;
#	if(term < UTFself)
#		return tgets(b, term);
	str: string;
	ch := -1;
	for (;;) {
		start := b.index;
		n := 0;
		buf := b.buffer;
		size := b.size;
		idx := b.index;
		while(idx < size){
			# a byte below 16r80 is its own character: no call
			# for it (a call a byte was most of the cost of
			# reading a line)
			c := int buf[idx];
			i = 1;
			if(c >= 16r80){
				(c, i, nil) = sys->byte2char(buf[0:size], idx);
				if(i == 0)	# too few bytes for full Rune
					break;
			}
			ch = c;
			n += i;
			idx += i;
			if(ch == term)
				break;
		}
		b.index = idx;
		if(n > 0){
			if(ch != Sys->UTFerror)
				str += string buf[start:start+n];
			else while(start < idx){
				# a bad byte at the end alone would be taken
				# for the start of a character, and left out
				(ch, i, nil) = sys->byte2char(buf[0:size], start);
				str[len str] = ch;
				start += i;
			}
		}
		if(ch == term)
			return str;
		if (more(b) < 0)
			break;
	}
	return str;	# nil at EOF
}

Iobuf.gett(b: self ref Iobuf, s: string): string
{
	cksys();
	r := "";
	if ((b.mode&~Flags) == OWRITE || (ch := b.getc()) < 0)
		return nil;
	do {
		r[len r] = ch;
		for (i:=0; i<len(s); i++)
			if (ch == s[i])
				return r;
	} while ((ch = b.getc()) >= 0);
	return r;
}

read2write(b: ref Iobuf)
{
	# last operation was a read
	b.bufpos += big b.index;
	b.size = 0;
	b.index = 0;
	b.lastop = OWRITE;
}

Iobuf.write(b: self ref Iobuf, buf: array of byte, n: int): int
{
	cksys();
	if(b.lastop != OWRITE) {
		if((b.mode&~Flags) == OREAD)
			return ERROR;
		read2write(b);
	}
	start := 0;
	k := n;
	while(k > 0){
		nw := Bufsize - b.index;
		if(nw > k)
			nw = k;
		end := start + nw;
		b.buffer[b.index:] = buf[start:end];
		start = end;
		b.index += nw;
		k -= nw;
		if(b.index > b.size)
			b.size = b.index;
		b.dirty = 1;
		if(b.size == Bufsize && writechunk(b) < 0)
			return ERROR;
	}
	return n;
}

Iobuf.putb(b: self ref Iobuf, c: byte): int
{
	cksys();
	if(b.lastop != OWRITE) {
		if((b.mode&~Flags) == OREAD)
			return ERROR;
		read2write(b);
	}
	b.buffer[b.index++] = c;
	if(b.index > b.size)
		b.size = b.index;
	b.dirty = 1;
	if(b.size >= Bufsize) {
		if (b.fd == nil)
			return ERROR;
		if (writechunk(b) < 0)
			return ERROR;
	}
	return 0;
}

Iobuf.putc(b: self ref Iobuf, c: int): int
{
	cksys();
	if(b.lastop != OWRITE) {
		if ((b.mode&~Flags) == OREAD)
			return ERROR;
		read2write(b);
	}
	if(c < UTFself)
		b.buffer[b.index++] = byte c;
	else
		b.index += sys->char2byte(c, b.buffer, b.index);
	if (b.index > b.size)
		b.size = b.index;
	b.dirty = 1;
	if (b.size >= Bufsize) {
		if (writechunk(b) < 0)
			return ERROR;
	}
	return 0;
}

Iobuf.puts(b: self ref Iobuf, s: string): int
{
	cksys();
	if(b.lastop != OWRITE) {
		if ((b.mode&~Flags) == OREAD)
			return ERROR;
		read2write(b);
	}
	n := len s;
	if (n == 0)
		return 0;
	ind := b.index;
	buf := b.buffer;
	for(i := 0; i < n; i++){
		c := s[i];
		if(c < UTFself)
			buf[ind++] = byte c;
		else
			ind += sys->char2byte(c, buf, ind);
		if(ind >= Bufsize){
			b.index = ind;
			if(ind > b.size)
				b.size = ind;
			b.dirty = 1;
			if(writechunk(b) < 0)
				return ERROR;
			ind = b.index;
		}
	}
	if (ind != b.index)
		b.dirty = 1;	# or as it is: writechunk can leave part of a character
	b.index = ind;
	if (ind > b.size)
		b.size = ind;
	return n;
}

filler(b: ref Iobuf): ref Filler
{
	for (f := fillers; f != nil; f = f.next)
		if(f.iobuf == b)
			return f;
	return nil;
}

Iobuf.setfill(b: self ref Iobuf, fill: BufioFill)
{
	cksys();
	if ((f := filler(b)) != nil)
		f.fill = fill;
	else
		fillers = ref Filler(b, fill, fillers);
}

nofill(b: ref Iobuf)
{
	prev: ref Filler;
	for(f := fillers; f != nil; f = f.next) {
		if(f.iobuf == b) {
			if (prev == nil)
				fillers = f.next;
			else
				prev.next = f.next;
		}
		prev = f;
	}
}
