implement Git;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "keyring.m";
	keyring: Keyring;
include "string.m";
	str: String;
include "filter.m";
	inflate: Filter;
	deflate: Filter;
include "encoding.m";
	base16: Encoding;
	base64: Encoding;
include "dial.m";
	dial: Dial;
include "url.m";
	url: Url;
	ParsedUrl: import url;
include "legacy.m";

include "webclient.m";
	webclient: Webclient;
	Header: import webclient;
include "names.m";
	names: Names;
include "workdir.m";
	workdir: Workdir;
include "crc.m";
	crcmod: Crc;
	CRCstate: import crcmod;

include "git.m";

# Internal type for pack indexing
Idxent: adt {
	hash: Hash;
	offset: big;
	crc: int;
};

# A set of hashes, or a map from them to offsets in a pack
Hset: adt {
	b: array of list of (Hash, big);

	new:	fn(): ref Hset;
	find:	fn(s: self ref Hset, h: Hash): (int, big);
	add:	fn(s: self ref Hset, h: Hash, v: big): int;	# 0: it was there
};

# A tree's files by path
Pmap: adt {
	b: array of list of ref IndexEntry;

	new:	fn(): ref Pmap;
	find:	fn(m: self ref Pmap, path: string): ref IndexEntry;
	add:	fn(m: self ref Pmap, e: ref IndexEntry);
};

# An object's header in a pack
Objhdr: adt {
	otype:	int;
	size:	int;		# inflated
	baseoff:	big;		# of an ofs-delta
	base:	Hash;		# of a ref-delta
	data:	big;		# where its zlib stream begins
};

# Objects of a pack made lately, so that what is a delta of one is not
# made from the start of its chain again
Ocache: adt {
	off:	array of big;
	otype:	array of int;
	data:	array of array of byte;

	get:	fn(c: self ref Ocache, off: big): (int, array of byte);
	put:	fn(c: self ref Ocache, off: big, otype: int, data: array of byte);
};

# No object larger than this is made: sizes are what a pack, a delta or
# a loose object says they are.  A chain of deltas is git's longest.
MAXOBJ:	con 256*1024*1024;
MAXCHAIN:	con 4096;

# HTTP body reader with chunked transfer decoding
BodyReader: adt {
	fd: ref Sys->FD;
	chunked: int;		# 1 if Transfer-Encoding: chunked
	chunkrem: int;		# bytes remaining in current chunk
	started: int;		# 1 after first chunk header read
	eof: int;
};

stderr: ref Sys->FD;

init(): string
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);

	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return sprint("load Bufio: %r");

	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return sprint("load Keyring: %r");

	str = load String String->PATH;
	if(str == nil)
		return sprint("load String: %r");

	inflate = load Filter Filter->INFLATEPATH;
	if(inflate == nil)
		return sprint("load inflate: %r");
	inflate->init();

	deflate = load Filter Filter->DEFLATEPATH;
	if(deflate == nil)
		return sprint("load deflate: %r");
	deflate->init();

	base16 = load Encoding Encoding->BASE16PATH;
	if(base16 == nil)
		return sprint("load base16: %r");

	base64 = load Encoding Encoding->BASE64PATH;
	if(base64 == nil)
		return sprint("load base64: %r");

	names = load Names Names->PATH;
	if(names == nil)
		return sprint("load Names: %r");
	workdir = load Workdir Workdir->PATH;
	if(workdir == nil)
		return sprint("load Workdir: %r");
	dial = load Dial Dial->PATH;
	if(dial == nil)
		return sprint("load Dial: %r");

	url = load Url Url->PATH;
	if(url == nil)
		return sprint("load Url: %r");
	url->init();

	# git is an exception to the core (/lib/sh/core): git hosts speak
	# the public web's TLS.  The HTTP client, and the TLS it loads at
	# init, are loaded in a process with the legacy pieces
	# (legacy(2)); the caller's is left as it is (git/fs mounts
	# /mnt/git in it after this init: a name space forked here took the
	# mount with it)
	wr := chan of (Webclient, string);
	spawn legacyweb(wr);
	(wc, err) := <-wr;
	if(err != nil)
		return err;
	webclient = wc;

	crcmod = load Crc Crc->PATH;
	if(crcmod == nil)
		return sprint("load Crc: %r");

	return nil;
}

# =====================================================================
# Hash ADT
# =====================================================================

Hash.eq(h: self Hash, o: Hash): int
{
	if(h.a == nil || o.a == nil)
		return h.a == nil && o.a == nil;
	for(i := 0; i < SHA1SIZE; i++)
		if(h.a[i] != o.a[i])
			return 0;
	return 1;
}

Hash.hex(h: self Hash): string
{
	if(h.a == nil)
		return "0000000000000000000000000000000000000000";
	s := "";
	for(i := 0; i < SHA1SIZE; i++)
		s += sprint("%02x", int h.a[i]);
	return s;
}

Hash.isnil(h: self Hash): int
{
	if(h.a == nil)
		return 1;
	for(i := 0; i < SHA1SIZE; i++)
		if(h.a[i] != byte 0)
			return 0;
	return 1;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

parsehash(s: string): (Hash, string)
{
	if(len s < HEXSIZE)
		return (nullhash(), "short hash string");
	a := array [SHA1SIZE] of byte;
	for(i := 0; i < SHA1SIZE; i++) {
		hi := hexval(s[2*i]);
		lo := hexval(s[2*i+1]);
		if(hi < 0 || lo < 0)
			return (nullhash(), "bad hex in hash");
		a[i] = byte ((hi << 4) | lo);
	}
	h: Hash;
	h.a = a;
	return (h, nil);
}

nullhash(): Hash
{
	h: Hash;
	h.a = array [SHA1SIZE] of { * => byte 0 };
	return h;
}

hashobj(otype: int, data: array of byte): Hash
{
	# Git object hash: SHA-1("type size\0" + data)
	# Build header with explicit null byte (Limbo strings may truncate at \0)
	hdrstr := typename(otype) + " " + string len data;
	hdrbytes := array of byte hdrstr;
	hdr := array [len hdrbytes + 1] of byte;
	for(i := 0; i < len hdrbytes; i++)
		hdr[i] = hdrbytes[i];
	hdr[len hdrbytes] = byte 0;
	digest := array [Keyring->SHA1dlen] of byte;
	state := keyring->sha1(hdr, len hdr, nil, nil);
	keyring->sha1(data, len data, digest, state);
	h: Hash;
	h.a = digest;
	return h;
}

typename(otype: int): string
{
	case otype {
	OBJ_COMMIT => return "commit";
	OBJ_TREE   => return "tree";
	OBJ_BLOB   => return "blob";
	OBJ_TAG    => return "tag";
	}
	return "unknown";
}

typenum(name: string): int
{
	case name {
	"commit" => return OBJ_COMMIT;
	"tree"   => return OBJ_TREE;
	"blob"   => return OBJ_BLOB;
	"tag"    => return OBJ_TAG;
	}
	return 0;
}

# =====================================================================
# Inflate helpers
# =====================================================================

# Decompress a complete zlib-compressed buffer, to no more than max bytes.
zdecompress(input: array of byte, max: int): (array of byte, string)
{
	rq := inflate->start("z");
	out: list of array of byte;
	total := 0;
	inoff := 0;

	for(;;) {
		pick m := <-rq {
		Start =>
			;
		Fill =>
			n := len input - inoff;
			if(n > len m.buf)
				n = len m.buf;
			m.buf[0:] = input[inoff:inoff+n];
			inoff += n;
			m.reply <-= n;
		Result =>
			if(len m.buf > max - total) {
				m.reply <-= -1;
				return (nil, "inflate: more than there should be");
			}
			if(len m.buf > 0) {
				chunk := array [len m.buf] of byte;
				chunk[0:] = m.buf;
				out = chunk :: out;
				total += len chunk;
			}
			m.reply <-= 0;
		Finished =>
			return (concatbytes(out, total), nil);
		Error =>
			return (nil, "inflate: " + m.e);
		}
	}
}

# Decompress from a file at a given offset what should be size bytes.
# Returns (decompressed_data, consumed_bytes, err).
zdecompress_fd(fd: ref Sys->FD, offset: big, size: int): (array of byte, int, string)
{
	rq := inflate->start("z");
	out: list of array of byte;
	total := 0;
	consumed := 0;

	for(;;) {
		pick m := <-rq {
		Start =>
			;
		Fill =>
			n := sys->pread(fd, m.buf, len m.buf, offset + big consumed);
			if(n < 0) {
				# the filter ends at this and says nothing
				err := sprint("read: %r");
				m.reply <-= -1;
				return (nil, consumed, err);
			}
			consumed += n;
			m.reply <-= n;
		Result =>
			if(len m.buf > size - total) {
				m.reply <-= -1;
				return (nil, consumed, "object is larger than its header says");
			}
			if(len m.buf > 0) {
				chunk := array [len m.buf] of byte;
				chunk[0:] = m.buf;
				out = chunk :: out;
				total += len chunk;
			}
			m.reply <-= 0;
		Finished =>
			# m.buf contains unconsumed input data
			consumed -= len m.buf;
			if(total != size)
				return (nil, consumed, "object is smaller than its header says");
			return (concatbytes(out, total), consumed, nil);
		Error =>
			return (nil, consumed, "inflate: " + m.e);
		}
	}
}

copybytes(dst: array of byte, doff: int, src: array of byte, soff, n: int)
{
	dst[doff:] = src[soff:soff+n];
}

concatbytes(chunks: list of array of byte, total: int): array of byte
{
	result := array [total] of byte;
	off := total;
	for(l := chunks; l != nil; l = tl l) {
		c := hd l;
		off -= len c;
		copybytes(result, off, c, 0, len c);
	}
	return result;
}

# =====================================================================
# Pkt-line Protocol
# =====================================================================

pktread(fd: ref Sys->FD): (array of byte, string)
{
	# Read 4-byte hex length
	lenbuf := array [4] of byte;
	n := readn(fd, lenbuf, 4);
	if(n != 4)
		return (nil, "pktread: short length");

	pktlen := 0;
	for(i := 0; i < 4; i++) {
		v := hexval(int lenbuf[i]);
		if(v < 0)
			return (nil, "pktread: bad hex digit");
		pktlen = (pktlen << 4) | v;
	}

	# Flush packet
	if(pktlen == 0)
		return (nil, nil);

	# Delimiter packet
	if(pktlen == 1)
		return (array [0] of byte, nil);

	if(pktlen < 4)
		return (nil, "pktread: invalid length");

	datalen := pktlen - 4;
	data := array [datalen] of byte;
	n = readn(fd, data, datalen);
	if(n != datalen)
		return (nil, sprint("pktread: short data (%d/%d)", n, datalen));

	return (data, nil);
}

# Read a pkt-line from a BodyReader (handles chunked transfer encoding).
bpktread(br: ref BodyReader): (array of byte, string)
{
	lenbuf := array [4] of byte;
	n := breadn(br, lenbuf, 4);
	if(n != 4)
		return (nil, "pktread: short length");

	pktlen := 0;
	for(i := 0; i < 4; i++) {
		v := hexval(int lenbuf[i]);
		if(v < 0)
			return (nil, sprint("pktread: bad hex digit (0x%02x at pos %d)", int lenbuf[i], i));
		pktlen = (pktlen << 4) | v;
	}

	if(pktlen == 0)
		return (nil, nil);

	if(pktlen == 1)
		return (array [0] of byte, nil);

	if(pktlen < 4)
		return (nil, "pktread: invalid length");

	datalen := pktlen - 4;
	data := array [datalen] of byte;
	n = breadn(br, data, datalen);
	if(n != datalen)
		return (nil, sprint("pktread: short data (%d/%d)", n, datalen));

	return (data, nil);
}

pktwrite(fd: ref Sys->FD, data: array of byte): string
{
	if(len data > 65516)
		return "pktwrite: more than a packet holds";
	pkt := mkpktline(data);
	if(sys->write(fd, pkt, len pkt) != len pkt)
		return sprint("pktwrite: %r");
	return nil;
}

pktflush(fd: ref Sys->FD): string
{
	flush := array of byte "0000";
	if(sys->write(fd, flush, 4) != 4)
		return "pktflush: write failed";
	return nil;
}

readn(fd: ref Sys->FD, buf: array of byte, n: int): int
{
	total := 0;
	while(total < n) {
		r := sys->read(fd, buf[total:], n - total);
		if(r <= 0)
			break;
		total += r;
	}
	return total;
}

# Read from a BodyReader, handling chunked transfer encoding.
bread(br: ref BodyReader, buf: array of byte, n: int): int
{
	if(br.eof)
		return 0;
	if(!br.chunked)
		return sys->read(br.fd, buf, n);

	# Chunked mode: read through chunk boundaries
	total := 0;
	while(total < n && !br.eof) {
		if(br.chunkrem == 0) {
			br.chunkrem = chunksize(br);
			if(br.chunkrem <= 0) {
				br.eof = 1;
				return total;
			}
		}
		want := n - total;
		if(want > br.chunkrem)
			want = br.chunkrem;
		r := sys->read(br.fd, buf[total:], want);
		if(r <= 0) {
			br.eof = 1;
			return total;
		}
		total += r;
		br.chunkrem -= r;
	}
	return total;
}

# The next chunk's size, from its line: hex digits, then whatever
# extension there is, to the newline; -1 if it is no such line.
chunksize(br: ref BodyReader): int
{
	if(br.started) {
		# the end of the chunk before
		crlf := array [2] of byte;
		if(readn(br.fd, crlf, 2) != 2)
			return -1;
	}
	br.started = 1;
	b := array [1] of byte;
	size := 0;
	digits := 0;
	insize := 1;
	for(i := 0; i < 1024; i++) {
		if(sys->read(br.fd, b, 1) != 1)
			return -1;
		if(b[0] == byte '\n') {
			if(digits == 0)
				return -1;
			return size;
		}
		v := -1;
		if(insize)
			v = hexval(int b[0]);
		if(v < 0) {
			insize = 0;
			continue;
		}
		if(size > 16r7ffffff)
			return -1;
		size = (size << 4) | v;
		digits++;
	}
	return -1;
}

# Read exactly n bytes from BodyReader.
breadn(br: ref BodyReader, buf: array of byte, n: int): int
{
	total := 0;
	while(total < n) {
		r := bread(br, buf[total:], n - total);
		if(r <= 0)
			break;
		total += r;
	}
	return total;
}

# =====================================================================
# Object Parsing
# =====================================================================

parsecommit(data: array of byte): (ref Commit, string)
{
	s := string data;
	c := ref Commit;
	c.parents = nil;
	c.tree = nullhash();
	havetree := 0;

	for(;;) {
		(line, rest) := splitline(s);
		if(line == nil || line == "") {
			c.msg = rest;
			break;
		}
		s = rest;

		(key, val) := splitfirst(line, ' ');
		case key {
		"tree" =>
			(h, err) := parsehash(val);
			if(err != nil)
				return (nil, "bad tree hash: " + err);
			c.tree = h;
			havetree = 1;
		"parent" =>
			(h, err) := parsehash(val);
			if(err != nil)
				return (nil, "bad parent hash: " + err);
			c.parents = h :: c.parents;
		"author" =>
			c.author = val;
		"committer" =>
			c.committer = val;
		}
	}

	if(!havetree)
		return (nil, "commit has no tree");
	c.parents = revhashes(c.parents);
	return (c, nil);
}

parsetree(data: array of byte): (array of TreeEntry, string)
{
	entries: list of TreeEntry;
	i := 0;
	while(i < len data) {
		# Format: "mode name\0<20-byte-hash>"
		sp := i;
		while(sp < len data && data[sp] != byte ' ')
			sp++;
		if(sp >= len data)
			return (nil, "malformed tree: no space");

		mode := 0;
		for(j := i; j < sp; j++) {
			c := int data[j] - '0';
			if(c < 0 || c > 7)
				return (nil, "bad octal in tree mode");
			mode = (mode << 3) | c;
		}

		nul := sp + 1;
		while(nul < len data && data[nul] != byte 0)
			nul++;
		if(nul >= len data)
			return (nil, "malformed tree: no null");

		name := string data[sp+1:nul];
		# The name becomes a file's: checkout, the index and git/fs each
		# add it to a directory's.  Any name was taken, so a tree with an
		# entry ".." (or ".git", or "a/b") wrote where its author chose.
		if(!validtreename(name))
			return (nil, "tree has an entry with an unsafe name");

		hashstart := nul + 1;
		if(hashstart + SHA1SIZE > len data)
			return (nil, "malformed tree: short hash");
		h: Hash;
		h.a = array [SHA1SIZE] of byte;
		copybytes(h.a, 0, data, hashstart, SHA1SIZE);

		e: TreeEntry;
		e.mode = mode;
		e.name = name;
		e.hash = h;
		entries = e :: entries;

		i = hashstart + SHA1SIZE;
	}

	n := 0;
	for(l := entries; l != nil; l = tl l)
		n++;
	result := array [n] of TreeEntry;
	i = n - 1;
	for(l = entries; l != nil; l = tl l)
		result[i--] = hd l;

	return (result, nil);
}

# A tree entry's name is one component of a path in the work tree: not
# empty, not "." or "..", with no slash or control character, and nothing
# a host file system reads as ".git" (git's own verify_path: any case,
# NTFS's trailing dots and blanks, its streams and its short name, the
# code points HFS+ ignores).  A backslash separates components where the
# host is Windows, so each part between them is held to the same.
validtreename(name: string): int
{
	if(name == nil || name == "")
		return 0;
	for(i := 0; i < len name; i++) {
		c := name[i];
		if(c == '/' || c < 16r20 || c == 16r7f)
			return 0;
	}
	start := 0;
	for(i = 0; i <= len name; i++)
		if(i == len name || name[i] == '\\') {
			if(!validtreepart(name[start:i]))
				return 0;
			start = i + 1;
		}
	return 1;
}

validtreepart(s: string): int
{
	if(s == "")
		return 1;	# beside a backslash; the whole name is not empty
	t := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == ':')
			break;
		if((c >= 16r200c && c <= 16r200f) || (c >= 16r202a && c <= 16r202e) ||
		   (c >= 16r206a && c <= 16r206f) || c == 16rfeff)
			continue;
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		t[len t] = c;
	}
	while(len t > 0 && (t[len t - 1] == '.' || t[len t - 1] == ' '))
		t = t[0:len t - 1];
	# "", "." and ".." are what is left of names of dots and blanks alone
	if(s == "." || s == ".." || t == "" || t == ".git" || t == "git~1")
		return 0;
	return 1;
}

parsetag(data: array of byte): (ref Tag, string)
{
	s := string data;
	t := ref Tag;
	t.obj = nullhash();

	for(;;) {
		(line, rest) := splitline(s);
		if(line == nil || line == "") {
			t.msg = rest;
			break;
		}
		s = rest;

		(key, val) := splitfirst(line, ' ');
		case key {
		"object" =>
			(h, err) := parsehash(val);
			if(err != nil)
				return (nil, "bad tag object hash: " + err);
			t.obj = h;
		"type" =>
			t.otype = typenum(val);
		"tag" =>
			t.name = val;
		"tagger" =>
			t.tagger = val;
		}
	}

	return (t, nil);
}

# =====================================================================
# Delta Application
# =====================================================================

applydelta(base, delta: array of byte): (array of byte, string)
{
	(srcsize, off) := readvarint(delta, 0);
	if(off < 0)
		return (nil, "delta too short");
	if(srcsize != len base)
		return (nil, sprint("delta source size mismatch: %d vs %d", srcsize, len base));
	tgtsize: int;
	(tgtsize, off) = readvarint(delta, off);
	if(off < 0)
		return (nil, "delta too short");
	if(tgtsize < 0 || tgtsize > MAXOBJ)
		return (nil, "delta: result too large");

	# Looked over before room is made for what it says it makes, which
	# is anyone's number
	(nil, err) := rundelta(base, delta, off, tgtsize, nil);
	if(err != nil)
		return (nil, err);
	return rundelta(base, delta, off, tgtsize, array [tgtsize] of byte);
}

rundelta(base, delta: array of byte, off, tgtsize: int, result: array of byte): (array of byte, string)
{
	roff := 0;
	while(off < len delta) {
		cmd := int delta[off++];
		if(cmd & 16r80) {
			# Copy from source: the bytes of an offset and a size,
			# those that are not zero
			cp := array [7] of { * => 0 };
			for(i := 0; i < 7; i++)
				if(cmd & (1 << i)) {
					if(off >= len delta)
						return (nil, "delta copy cut short");
					cp[i] = int delta[off++];
				}
			cpoff := cp[0] | cp[1] << 8 | cp[2] << 16 | cp[3] << 24;
			cpsize := cp[4] | cp[5] << 8 | cp[6] << 16;
			if(cpsize == 0)
				cpsize = 16r10000;
			if(cpoff < 0 || cpoff > len base || cpsize > len base - cpoff)
				return (nil, "delta copy out of bounds");
			if(cpsize > tgtsize - roff)
				return (nil, "delta result overflow");
			if(result != nil)
				result[roff:] = base[cpoff:cpoff+cpsize];
			roff += cpsize;
		} else if(cmd != 0) {
			if(cmd > len delta - off)
				return (nil, "delta insert out of bounds");
			if(cmd > tgtsize - roff)
				return (nil, "delta result overflow");
			if(result != nil)
				result[roff:] = delta[off:off+cmd];
			off += cmd;
			roff += cmd;
		} else
			return (nil, "delta: reserved command 0");
	}
	if(roff != tgtsize)
		return (nil, sprint("delta: result size mismatch %d vs %d", roff, tgtsize));
	return (result, nil);
}

# The number at off and where it ends, -1 if it is cut short; one that is
# no int is -1
readvarint(data: array of byte, off: int): (int, int)
{
	val := big 0;
	shift := 0;
	for(;;) {
		if(off >= len data)
			return (-1, -1);
		b := int data[off++];
		if(shift < 35)
			val |= big (b & 16r7f) << shift;
		else if(b & 16r7f)
			val = big 1 << 40;
		if((b & 16r80) == 0)
			break;
		if(shift < 35)
			shift += 7;
	}
	if(val > big 16r7fffffff)
		return (-1, off);
	return (int val, off);
}

# =====================================================================
# Pack Index
# =====================================================================

PackIdx.find(idx: self ref PackIdx, h: Hash): (big, int)
{
	if(h.a == nil)
		return (big 0, 0);

	fb := int h.a[0];
	lo := 0;
	if(fb > 0)
		lo = idx.fanout[fb - 1];
	hi := idx.fanout[fb];

	while(lo < hi) {
		mid := (lo + hi) / 2;
		cmp := hashcmp(idx.hashes, mid * SHA1SIZE, h.a);
		if(cmp < 0)
			lo = mid + 1;
		else if(cmp > 0)
			hi = mid;
		else {
			off := idx.offsets[mid];
			if(off & int 16r80000000) {
				lidx := off & int 16r7fffffff;
				if(idx.largeoffsets != nil && lidx < len idx.largeoffsets)
					return (idx.largeoffsets[lidx], 1);
				return (big 0, 0);
			}
			return (big off, 1);
		}
	}

	return (big 0, 0);
}

hashcmp(hashes: array of byte, off: int, h: array of byte): int
{
	for(i := 0; i < SHA1SIZE; i++) {
		a := int hashes[off + i];
		b := int h[i];
		if(a < b) return -1;
		if(a > b) return 1;
	}
	return 0;
}

readpackidx(idxpath: string): (ref PackIdx, string)
{
	fd := sys->open(idxpath, Sys->OREAD);
	if(fd == nil)
		return (nil, sprint("open %s: %r", idxpath));

	hdr := array [8] of byte;
	if(readn(fd, hdr, 8) != 8)
		return (nil, "short idx header");

	ver := getbe32(hdr, 4);
	if(hdr[0] != byte 16rff || hdr[1] != byte 16r74 || hdr[2] != byte 16r4f || hdr[3] != byte 16r63)
		return (nil, sprint("bad idx magic: %02x%02x%02x%02x", int hdr[0], int hdr[1], int hdr[2], int hdr[3]));
	if(ver != 2)
		return (nil, sprint("unsupported idx version: %d", ver));

	fanbuf := array [256 * 4] of byte;
	if(readn(fd, fanbuf, len fanbuf) != len fanbuf)
		return (nil, "short fanout");
	fanout := array [256] of int;
	for(i := 0; i < 256; i++)
		fanout[i] = getbe32(fanbuf, i * 4);
	# The counts are the file's own: they say how much to read and where
	# to look, so they are held to its length and to their order
	(ok, dir) := sys->fstat(fd);
	if(ok < 0)
		return (nil, sprint("stat %s: %r", idxpath));
	nobj := fanout[255];
	last := 0;
	for(i = 0; i < 256; i++) {
		if(fanout[i] < last)
			return (nil, "bad fanout");
		last = fanout[i];
	}
	left := dir.length - big (8 + 256*4 + 2*SHA1SIZE);
	if(nobj > 16r3ffffff || big nobj * big (SHA1SIZE + 8) > left)
		return (nil, "short idx: fewer objects than it says");
	left -= big nobj * big (SHA1SIZE + 8);


	hashdata := array [nobj * SHA1SIZE] of byte;
	if(readn(fd, hashdata, len hashdata) != len hashdata)
		return (nil, "short hash data");

	# Skip CRC32s
	crcdata := array [nobj * 4] of byte;
	if(readn(fd, crcdata, len crcdata) != len crcdata)
		return (nil, "short crc data");

	offdata := array [nobj * 4] of byte;
	if(readn(fd, offdata, len offdata) != len offdata)
		return (nil, "short offset data");
	offsets := array [nobj] of int;
	for(i = 0; i < nobj; i++)
		offsets[i] = getbe32(offdata, i * 4);

	nlarge := 0;
	for(i = 0; i < nobj; i++)
		if(offsets[i] & int 16r80000000)
			nlarge++;

	largeoff: array of big;
	if(big nlarge * big 8 > left)
		return (nil, "short large offset data");
	if(nlarge > 0) {
		lobuf := array [nlarge * 8] of byte;
		if(readn(fd, lobuf, len lobuf) != len lobuf)
			return (nil, "short large offset data");
		largeoff = array [nlarge] of big;
		for(i = 0; i < nlarge; i++)
			largeoff[i] = getbe64(lobuf, i * 8);
	}

	idx := ref PackIdx(fanout, hashdata, offsets, largeoff, nobj);
	return (idx, nil);
}

# Generate a v2 .idx file from a .pack file
indexpack(packpath: string): string
{
	if(len packpath < 6 || packpath[len packpath - 5:] != ".pack")
		return "not a pack: its name does not end .pack";
	fd := sys->open(packpath, Sys->OREAD);
	if(fd == nil)
		return sprint("open %s: %r", packpath);
	(ok, dir) := sys->fstat(fd);
	if(ok < 0)
		return sprint("stat %s: %r", packpath);
	if(dir.length > big 16r7fffffff)
		return "pack too large";
	end := dir.length - big SHA1SIZE;	# where the objects end

	hdr := array [12] of byte;
	if(end < big 12 || readn(fd, hdr, 12) != 12)
		return "short pack header";
	if(string hdr[0:4] != "PACK")
		return "bad pack signature";
	ver := getbe32(hdr, 4);
	if(ver != 2 && ver != 3)
		return sprint("unsupported pack version: %d", ver);
	nobj := getbe32(hdr, 8);
	# the least an object is: a byte of header and an empty zlib stream
	if(nobj < 0 || big nobj * big 9 > end - big 12)
		return "pack has fewer objects than it says";

	# What came from the network is what was sent, or it is not used
	packsha := array [SHA1SIZE] of byte;
	if((err := packsum(fd, end, packsha)) != nil)
		return err;

	ents := array [nobj] of ref Idxent;
	at := Hset.new();
	cache := newocache();
	undone: list of ref Idxent;
	offset := big 12;
	for(i := 0; i < nobj; i++) {
		(o, herr) := objhdr(fd, offset);
		if(herr != nil)
			return sprint("pack object %d: %s", i, herr);
		(data, consumed, derr) := zdecompress_fd(fd, o.data, o.size);
		if(derr != nil)
			return sprint("pack object %d: %s", i, derr);
		next := o.data + big consumed;
		if(next > end)
			return sprint("pack object %d: runs past the pack's end", i);

		raw := array [int (next - offset)] of byte;
		if(preadn(fd, raw, len raw, offset) != len raw)
			return sprint("pack object %d: read: %r", i);
		e := ents[i] = ref Idxent(nullhash(), offset, crcmod->crc(crcmod->init(0, int 16rffffffff), raw, len raw));
		if(o.otype < OBJ_OFS_DELTA) {
			e.hash = hashobj(o.otype, data);
			at.add(e.hash, offset);
			cache.put(offset, o.otype, data);
		} else
			undone = e :: undone;
		offset = next;
	}
	if(offset != end)
		return "pack has more in it than its objects";

	# The deltas, each made and named.  A ref-delta's base may itself be
	# a delta not yet made, so round again for as long as any is
	for(;;) {
		todo: list of ref Idxent;
		for(; undone != nil; undone = tl undone)	# to the order they are in
			todo = hd undone :: todo;
		if(todo == nil)
			break;
		done := 0;
		why := "";
		for(; todo != nil; todo = tl todo) {
			e := hd todo;
			(otype, data, derr) := packobj(fd, e.offset, nil, at, cache);
			if(derr != nil) {
				why = derr;
				undone = e :: undone;
				continue;
			}
			e.hash = hashobj(otype, data);
			at.add(e.hash, e.offset);
			done++;
		}
		if(done == 0)
			return sprint("pack object at %bd: %s", (hd undone).offset, why);
	}
	sortidxents(ents);

	# Build index in memory so we can compute its SHA-1
	# Layout: header(8) + fanout(1024) + hashes(nobj*20) + crcs(nobj*4) + offsets(nobj*4) + packsha(20) + idxsha(20)
	idx := array [8 + 256*4 + nobj*(SHA1SIZE + 8) + 2*SHA1SIZE] of byte;
	putbe32(idx, 0, int 16rff744f63);
	putbe32(idx, 4, 2);
	wp := 8;
	j := 0;
	for(i = 0; i < 256; i++) {
		while(j < nobj && int ents[j].hash.a[0] <= i)
			j++;
		putbe32(idx, wp, j);
		wp += 4;
	}
	for(i = 0; i < nobj; i++) {
		copybytes(idx, wp + i*SHA1SIZE, ents[i].hash.a, 0, SHA1SIZE);
		putbe32(idx, wp + nobj*SHA1SIZE + i*4, ents[i].crc);
		putbe32(idx, wp + nobj*(SHA1SIZE + 4) + i*4, int ents[i].offset);
	}
	wp += nobj*(SHA1SIZE + 8);
	copybytes(idx, wp, packsha, 0, SHA1SIZE);
	wp += SHA1SIZE;
	idxsha := array [SHA1SIZE] of byte;
	keyring->sha1(idx, wp, idxsha, nil);
	copybytes(idx, wp, idxsha, 0, SHA1SIZE);

	idxpath := packpath[0:len packpath - 5] + ".idx";
	ofd := sys->create(idxpath, Sys->OWRITE, 8r644);
	if(ofd == nil)
		return sprint("create %s: %r", idxpath);
	if(sys->write(ofd, idx, len idx) != len idx)
		return sprint("write %s: %r", idxpath);
	return nil;
}

# The pack's SHA-1 is the one at its end, which is given
packsum(fd: ref Sys->FD, end: big, sum: array of byte): string
{
	buf := array [65536] of byte;
	st: ref Keyring->DigestState;
	for(off := big 0; off < end; ) {
		n := len buf;
		if(big n > end - off)
			n = int (end - off);
		n = sys->pread(fd, buf, n, off);
		if(n <= 0)
			return sprint("pack: read: %r");
		st = keyring->sha1(buf, n, nil, st);
		off += big n;
	}
	made := array [SHA1SIZE] of byte;
	keyring->sha1(nil, 0, made, st);
	if(preadn(fd, sum, SHA1SIZE, end) != SHA1SIZE)
		return "pack: short checksum";
	for(i := 0; i < SHA1SIZE; i++)
		if(sum[i] != made[i])
			return "pack is damaged: its checksum is another's";
	return nil;
}

preadn(fd: ref Sys->FD, buf: array of byte, n: int, off: big): int
{
	total := 0;
	while(total < n) {
		r := sys->pread(fd, buf[total:], n - total, off + big total);
		if(r <= 0)
			break;
		total += r;
	}
	return total;
}

objhdr(fd: ref Sys->FD, offset: big): (ref Objhdr, string)
{
	b := array [64] of byte;
	n := preadn(fd, b, len b, offset);
	if(n <= 0)
		return (nil, "short header");
	b = b[0:n];
	o := ref Objhdr;
	o.otype = (int b[0] >> 4) & 7;
	size := big (int b[0] & 16r0f);
	shift := 4;
	for(i := 1; int b[i-1] & 16r80; i++) {
		if(i >= n || shift > 32)
			return (nil, "bad object size");
		size |= big (int b[i] & 16r7f) << shift;
		shift += 7;
	}
	if(size > big MAXOBJ)
		return (nil, "object too large");
	o.size = int size;
	case o.otype {
	OBJ_COMMIT or OBJ_TREE or OBJ_BLOB or OBJ_TAG =>
		;
	OBJ_OFS_DELTA =>
		neg := big 0;
		for(k := 0; ; k++) {
			if(i >= n || k > 7)
				return (nil, "bad ofs-delta");
			c := int b[i++];
			neg = neg << 7 | big (c & 16r7f);
			if((c & 16r80) == 0)
				break;
			neg++;
		}
		# its base is before it, so a chain of these ends
		o.baseoff = offset - neg;
		if(neg == big 0 || o.baseoff < big 12)
			return (nil, "ofs-delta's base is outside the pack");
	OBJ_REF_DELTA =>
		if(n - i < SHA1SIZE)
			return (nil, "short ref-delta hash");
		o.base.a = array [SHA1SIZE] of byte;
		copybytes(o.base.a, 0, b, i, SHA1SIZE);
		i += SHA1SIZE;
	* =>
		return (nil, sprint("unknown object type %d", o.otype));
	}
	o.data = offset + big i;
	return (o, nil);
}

# The object at offset: what is not a delta, and the deltas from there
# back applied to it.  A ref-delta's base is found by idx, or by at while
# the index is being made.
packobj(fd: ref Sys->FD, offset: big, idx: ref PackIdx, at: ref Hset, cache: ref Ocache): (int, array of byte, string)
{
	deltas: list of (big, array of byte);
	held := 0;
	otype := 0;
	data: array of byte;
	for(n := 0; ; n++) {
		if(n > MAXCHAIN || held > MAXOBJ)
			return (0, nil, "chain of deltas too long");
		if(cache != nil) {
			(otype, data) = cache.get(offset);
			if(otype != 0)
				break;
		}
		(o, err) := objhdr(fd, offset);
		if(err != nil)
			return (0, nil, err);
		d: array of byte;
		(d, nil, err) = zdecompress_fd(fd, o.data, o.size);
		if(err != nil)
			return (0, nil, err);
		if(o.otype < OBJ_OFS_DELTA) {
			otype = o.otype;
			data = d;
			break;
		}
		deltas = (offset, d) :: deltas;
		held += len d;
		if(o.otype == OBJ_OFS_DELTA) {
			offset = o.baseoff;
			continue;
		}
		found := 0;
		if(idx != nil)
			(offset, found) = idx.find(o.base);
		else
			(found, offset) = at.find(o.base);
		if(!found)
			return (0, nil, "ref-delta base not found: " + o.base.hex());
	}
	for(; deltas != nil; deltas = tl deltas) {
		(off, d) := hd deltas;
		err: string;
		(data, err) = applydelta(data, d);
		if(err != nil)
			return (0, nil, err);
		if(cache != nil)
			cache.put(off, otype, data);
	}
	return (otype, data, nil);
}

NOCACHE:	con 256;
MAXCACHED:	con 256*1024;

newocache(): ref Ocache
{
	return ref Ocache(array [NOCACHE] of big, array [NOCACHE] of { * => 0 }, array [NOCACHE] of array of byte);
}

Ocache.get(c: self ref Ocache, off: big): (int, array of byte)
{
	i := int (off % big NOCACHE);
	if(c.otype[i] == 0 || c.off[i] != off)
		return (0, nil);
	return (c.otype[i], c.data[i]);
}

Ocache.put(c: self ref Ocache, off: big, otype: int, data: array of byte)
{
	if(len data > MAXCACHED)
		return;
	i := int (off % big NOCACHE);
	c.off[i] = off;
	c.otype[i] = otype;
	c.data[i] = data;
}

NHASH: con 4096;

Hset.new(): ref Hset
{
	return ref Hset(array [NHASH] of list of (Hash, big));
}

Hset.find(s: self ref Hset, h: Hash): (int, big)
{
	if(h.a == nil)
		return (0, big 0);
	for(l := s.b[int h.a[0] << 4 | int h.a[1] >> 4]; l != nil; l = tl l) {
		(k, v) := hd l;
		if(k.eq(h))
			return (1, v);
	}
	return (0, big 0);
}

Hset.add(s: self ref Hset, h: Hash, v: big): int
{
	if(h.a == nil || (s.find(h)).t0)
		return 0;
	i := int h.a[0] << 4 | int h.a[1] >> 4;
	s.b[i] = (h, v) :: s.b[i];
	return 1;
}

Pmap.new(): ref Pmap
{
	return ref Pmap(array [NHASH] of list of ref IndexEntry);
}

pathsum(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = h * 31 + s[i];
	return (h & 16r7fffffff) % NHASH;
}

Pmap.find(m: self ref Pmap, path: string): ref IndexEntry
{
	for(l := m.b[pathsum(path)]; l != nil; l = tl l)
		if((hd l).path == path)
			return hd l;
	return nil;
}

Pmap.add(m: self ref Pmap, e: ref IndexEntry)
{
	i := pathsum(e.path);
	m.b[i] = e :: m.b[i];
}

sortidxents(a: array of ref Idxent)
{
	idxsort(a, array [len a] of ref Idxent);
}

idxsort(a, b: array of ref Idxent)
{
	n := len a;
	if(n < 2)
		return;
	m := n/2;
	idxsort(a[0:m], b[0:m]);
	idxsort(a[m:], b[m:]);
	b[0:] = a;
	i := 0;
	j := m;
	for(k := 0; k < n; k++)
		if(j >= n || (i < m && hashcmp(b[i].hash.a, 0, b[j].hash.a) <= 0))
			a[k] = b[i++];
		else
			a[k] = b[j++];
}

# =====================================================================
# Pack File Reading
# =====================================================================

Pack.lookup(p: self ref Pack, h: Hash): (int, array of byte, string)
{
	(offset, found) := p.idx.find(h);
	if(!found)
		return (0, nil, "not found");

	fd := sys->open(p.path, Sys->OREAD);
	if(fd == nil)
		return (0, nil, sprint("open pack %s: %r", p.path));

	return packobj(fd, offset, p.idx, nil, nil);
}

openpack(packpath: string): (ref Pack, string)
{
	if(len packpath < 6 || packpath[len packpath - 5:] != ".pack")
		return (nil, "not a pack: its name does not end .pack");
	idxpath := packpath[0:len packpath - 5] + ".idx";
	(idx, err) := readpackidx(idxpath);
	if(err != nil)
		return (nil, err);
	p := ref Pack(packpath, idx);
	return (p, nil);
}

# =====================================================================
# Repository Operations
# =====================================================================

openrepo(path: string): (ref Repo, string)
{
	(rc, nil) := sys->stat(path);
	if(rc < 0)
		return (nil, sprint("stat %s: %r", path));

	r := ref Repo;
	r.path = path;
	r.packs = nil;

	# Load pack files
	packdir := path + "/objects/pack";
	(prc, nil) := sys->stat(packdir);
	if(prc >= 0) {
		fd := sys->open(packdir, Sys->OREAD);
		if(fd != nil) {
			for(;;) {
				(nread, dirs) := sys->dirread(fd);
				if(nread <= 0)
					break;
				for(i := 0; i < nread; i++) {
					name := dirs[i].name;
					if(len name > 5 && name[len name - 5:] == ".pack") {
						ppath := packdir + "/" + name;
						(p, err) := openpack(ppath);
						if(err == nil)
							r.packs = p :: r.packs;
					}
				}
			}
		}
	}

	return (r, nil);
}

initrepo(path: string, bare: int): (ref Repo, string)
{
	dirs := array [] of {
		path,
		path + "/objects",
		path + "/objects/pack",
		path + "/refs",
		path + "/refs/heads",
		path + "/refs/tags",
		path + "/refs/remotes",
	};

	for(i := 0; i < len dirs; i++) {
		dfd := sys->create(dirs[i], Sys->OREAD, Sys->DMDIR | 8r755);
		if(dfd == nil) {
			(rc, nil) := sys->stat(dirs[i]);
			if(rc < 0)
				return (nil, sprint("mkdir %s: %r", dirs[i]));
		}
	}

	(there, nil) := sys->stat(path + "/HEAD");
	if(there >= 0)
		return (nil, path + " is already a git repository");
	headfd := sys->create(path + "/HEAD", Sys->OWRITE, 8r644);
	if(headfd == nil)
		return (nil, sprint("create HEAD: %r"));
	headdata := array of byte "ref: refs/heads/main\n";
	if(sys->write(headfd, headdata, len headdata) != len headdata)
		return (nil, sprint("write HEAD: %r"));

	configfd := sys->create(path + "/config", Sys->OWRITE, 8r644);
	if(configfd == nil)
		return (nil, sprint("create config: %r"));
	config := "[core]\n\trepositoryformatversion = 0\n\tbare = ";
	if(bare)
		config += "true\n";
	else
		config += "false\n";
	if(onwindows())
		config += "\tfilemode = false\n";
	cfgdata := array of byte config;
	if(sys->write(configfd, cfgdata, len cfgdata) != len cfgdata)
		return (nil, sprint("write config: %r"));

	return openrepo(path);
}

Repo.readobj(r: self ref Repo, h: Hash): (int, array of byte, string)
{
	hexstr := h.hex();
	fd := sys->open(r.path + "/objects/" + hexstr[0:2] + "/" + hexstr[2:], Sys->OREAD);
	why := "object not found: " + hexstr;
	if(fd != nil) {
		(otype, data, err) := looseobj(fd);
		if(err == nil)
			return (otype, data, nil);
		why = "object " + hexstr + ": " + err;	# unless a pack has it
	}

	for(pl := r.packs; pl != nil; pl = tl pl) {
		p := hd pl;
		(nil, found) := p.idx.find(h);
		if(!found)
			continue;
		(otype, data, err) := p.lookup(h);
		if(err == nil)
			return (otype, data, nil);
		why = "object " + hexstr + ": " + err;
	}
	return (0, nil, why);
}

looseobj(fd: ref Sys->FD): (int, array of byte, string)
{
	(ok, dir) := sys->fstat(fd);
	if(ok < 0)
		return (0, nil, sprint("stat: %r"));
	if(dir.length > big MAXOBJ)
		return (0, nil, "object too large");
	raw := array [int dir.length] of byte;
	if(readn(fd, raw, len raw) != len raw)
		return (0, nil, "short read");
	(d, err) := zdecompress(raw, MAXOBJ);
	if(err != nil)
		return (0, nil, err);
	for(nul := 0; nul < len d && nul < 32; nul++)
		if(d[nul] == byte 0)
			break;
	if(nul >= len d || d[nul] != byte 0)
		return (0, nil, "malformed loose object");
	(typ, size) := splitfirst(string d[0:nul], ' ');
	otype := typenum(typ);
	if(otype == 0)
		return (0, nil, "unknown object type: " + typ);
	d = d[nul+1:];
	if(size != string len d)
		return (0, nil, "object is not the size its header says");
	return (otype, d, nil);
}

Repo.hasobj(r: self ref Repo, h: Hash): int
{
	(nil, nil, err) := r.readobj(h);
	return err == nil;
}

# A ref is read from the file of its name under .git, so the name is a
# ref's (or HEAD and its kind) and nothing else: what HEAD says, a symbolic
# ref's target and a caller's argument all arrive here, and "../../x" read
# the file it named.  A symbolic ref naming itself recursed without end.
Repo.readref(r: self ref Repo, name: string): (Hash, string)
{
	return readrefn(r, name, 0);
}

MAXSYMREF: con 5;
Enoref: con "ref not found: ";

readrefn(r: ref Repo, name: string, depth: int): (Hash, string)
{
	if(ishash(name))	# what a detached HEAD says
		return parsehash(name);
	if(!validrefname(name) && !pseudoref(name))
		return (nullhash(), "invalid ref name");
	if(depth > MAXSYMREF)
		return (nullhash(), "symbolic ref loop: " + name);

	path := r.path + "/" + name;
	(ok, dir) := sys->stat(path);
	if(ok >= 0 && (dir.qid.qtype & Sys->QTDIR) == 0) {
		(data, nil, err) := readfile(path);
		if(err != nil)
			return (nullhash(), "cannot read " + name + ": " + err);
		s := strtrim(string data);
		if(len s > 5 && s[0:5] == "ref: ")
			return readrefn(r, strtrim(s[5:]), depth + 1);
		h: Hash;
		(h, err) = parsehash(s);
		if(err != nil)
			err = name + " is damaged: " + err;
		return (h, err);
	}

	(l, perr) := packedrefs(r.path);
	if(perr != nil)
		return (nullhash(), perr);
	for(; l != nil; l = tl l) {
		(n, h) := hd l;
		if(n == name)
			return (h, nil);
	}
	return (nullhash(), Enoref + name);
}

ishash(s: string): int
{
	if(len s != HEXSIZE)
		return 0;
	for(i := 0; i < len s; i++)
		if(hexval(s[i]) < 0)
			return 0;
	return 1;
}

# packed-refs' lines are "hash name"; "^hash" is what the tag before is of
packedrefs(gitdir: string): (list of (string, Hash), string)
{
	(ok, nil) := sys->stat(gitdir + "/packed-refs");
	if(ok < 0)
		return (nil, nil);
	(data, nil, rerr) := readfile(gitdir + "/packed-refs");
	if(rerr != nil)
		return (nil, "cannot read packed-refs: " + rerr);
	bio := bufio->aopen(data);
	refs: list of (string, Hash);
	while((line := bio.gets('\n')) != nil) {
		line = strtrim(line);
		if(line == "" || line[0] == '#' || line[0] == '^')
			continue;
		(hex, name) := splitfirst(line, ' ');
		(h, err) := parsehash(hex);
		if(err == nil && len hex == HEXSIZE && validrefname(name))
			refs = (name, h) :: refs;
	}
	return (refs, nil);
}

# Each ref once, by name: one both packed and in a file of its own is
# what the file says
Repo.listrefs(r: self ref Repo): list of (string, Hash)
{
	refs := listrefs_dir(r, r.path + "/refs", "refs", nil);
	seen := Pmap.new();
	for(l := refs; l != nil; l = tl l) {
		(name, nil) := hd l;
		seen.add(ref IndexEntry(0, nullhash(), name));
	}
	for((l, nil) = packedrefs(r.path); l != nil; l = tl l) {
		(name, nil) := hd l;
		if(seen.find(name) == nil)
			refs = hd l :: refs;
	}

	n := 0;
	for(l = refs; l != nil; l = tl l)
		n++;
	a := array [n] of TreeEntry;
	for(l = refs; l != nil; l = tl l) {
		(name, h) := hd l;
		a[--n] = TreeEntry(0, name, h);
	}
	sorttreeentries(a);
	refs = nil;
	for(n = len a - 1; n >= 0; n--)
		refs = (a[n].name, a[n].hash) :: refs;
	return refs;
}

listrefs_dir(r: ref Repo, dirpath, prefix: string, refs: list of (string, Hash)): list of (string, Hash)
{
	fd := sys->open(dirpath, Sys->OREAD);
	if(fd == nil)
		return refs;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			name := prefix + "/" + dirs[i].name;
			fullpath := dirpath + "/" + dirs[i].name;
			if(dirs[i].qid.qtype & Sys->QTDIR) {
				refs = listrefs_dir(r, fullpath, name, refs);
			} else {
				(h, err) := r.readref(name);
				if(err == nil)
					refs = (name, h) :: refs;
			}
		}
	}
	return refs;
}

Repo.head(r: self ref Repo): (string, string)
{
	fd := sys->open(r.path + "/HEAD", Sys->OREAD);
	if(fd == nil)
		return (nil, sprint("open HEAD: %r"));
	buf := array [4096] of byte;
	n := readn(fd, buf, len buf);
	s := strtrim(string buf[0:n]);
	if(s == "")
		return (nil, "empty HEAD");
	if(len s > 5 && s[0:5] == "ref: ")
		return (strtrim(s[5:]), nil);
	return (s, nil);
}

# HEAD's commit and its tree, both nil hashes where there is no commit yet
Repo.headtree(r: self ref Repo): (Hash, Hash, string)
{
	(name, err) := r.head();
	if(err != nil)
		return (nullhash(), nullhash(), err);
	(h, rerr) := r.readref(name);
	# only a branch that is not there has no commit yet: one that could
	# not be read was taken for that, and the next commit, with no parent,
	# was written over it
	if(rerr != nil && (!validrefname(name) || !isprefix(Enoref, rerr)))
		return (nullhash(), nullhash(), "HEAD: " + rerr);
	if(rerr != nil || h.isnil())
		return (nullhash(), nullhash(), nil);
	tree: Hash;
	(tree, err) = r.committree(h);
	return (h, tree, err);
}

Repo.committree(r: self ref Repo, h: Hash): (Hash, string)
{
	(otype, data, err) := r.readobj(h);
	if(err != nil)
		return (nullhash(), err);
	if(otype != OBJ_COMMIT)
		return (nullhash(), h.hex() + " is not a commit");
	(c, cerr) := parsecommit(data);
	if(cerr != nil)
		return (nullhash(), "commit " + h.hex() + ": " + cerr);
	return (c.tree, nil);
}

Repo.checkout(r: self ref Repo, treehash: Hash, destpath: string): string
{
	(otype, data, err) := r.readobj(treehash);
	if(err != nil)
		return "read tree: " + err;
	if(otype != OBJ_TREE)
		return "not a tree object";

	(entries, perr) := parsetree(data);
	if(perr != nil)
		return "parse tree: " + perr;

	for(i := 0; i < len entries; i++) {
		e := entries[i];
		# parsetree refuses a name that is not one component of this
		# directory; asked again here, where the name becomes a path
		if(!validtreename(e.name))
			return "tree has an entry with an unsafe name";
		path := destpath + "/" + e.name;

		if(e.mode == 8r40000) {
			# Directory — create and recurse
			sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
			cerr := r.checkout(e.hash, path);
			if(cerr != nil)
				return cerr;
		} else if(e.mode == 8r160000) {
			# another repository's commit: a directory for it
			sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
		} else if((werr := putblob(r, e, path)) != nil)
			return werr;
	}
	return nil;
}

# The file at path made what e says.  A symbolic link is left out.
putblob(r: ref Repo, e: TreeEntry, path: string): string
{
	if(e.mode == 8r120000)
		return nil;
	(otype, data, err) := r.readobj(e.hash);
	if(err != nil)
		return "read blob " + e.name + ": " + err;
	if(otype != OBJ_BLOB)
		return e.name + ": not a blob";
	perm := 8r644;
	if(e.mode & 8r100)
		perm = 8r755;
	fd := sys->create(path, Sys->OWRITE, perm);
	if(fd == nil)
		return sprint("create %s: %r", path);
	if(len data > 0 && sys->write(fd, data, len data) != len data)
		return sprint("write %s: %r", path);
	# a file that was there kept the mode it had
	(ok, dir) := sys->fstat(fd);
	if(ok >= 0 && ((dir.mode & 8r111) != 0) != (perm == 8r755)) {
		d := sys->nulldir;
		d.mode = (dir.mode & ~8r111) | (perm & 8r111);
		sys->fwstat(fd, d);
	}
	return nil;
}

treefiles(repo: ref Repo, h: Hash): (list of IndexEntry, ref Pmap, string)
{
	m := Pmap.new();
	if(h.isnil())
		return (nil, m, nil);
	(l, err) := treeindex(repo, h, "", nil);
	if(err != nil)
		return (nil, nil, err);
	for(t := l; t != nil; t = tl t)
		m.add(ref hd t);
	return (l, m, nil);
}

# How many paths of the index are not as they are in tree, one not in
# both counted too
#
# What the index has at rel, or under it, made what the work tree has: a
# file that is gone goes from the index.  A symbolic link, or another
# repository, is left as it is: neither is made in the work tree here.
# Gives the entries, how many were added or dropped, and an error.
#
stage(gitdir, root, rel: string, entries: list of IndexEntry, verbose: int): (list of IndexEntry, int, string)
{
	path := root;
	if(rel != "")
		path += "/" + rel;
	new: list of IndexEntry;
	err: string;
	(ok, dir) := sys->stat(path);
	if(ok < 0)
		;
	else if(dir.qid.qtype & Sys->QTDIR)
		(new, err) = stagedir(gitdir, path, rel, nil, verbose);
	else
		(new, err) = stagefile(gitdir, path, rel, nil, verbose);
	if(err != nil)
		return (nil, 0, err);

	if(!filemode(gitdir))
		new = oldmodes(new, entries);

	n := 0;
	had := 0;
	links: list of string;
	kept: list of IndexEntry;
	for(; entries != nil; entries = tl entries) {
		e := hd entries;
		if(under(e.path, rel)) {
			had = 1;
			if(e.mode == 8r120000 || e.mode == 8r160000)
				links = e.path :: links;
			else {
				if(ok < 0) {
					n++;
					if(verbose)
						sys->fprint(sys->fildes(2), "remove %s\n", e.path);
				}
				continue;
			}
		} else if(new != nil && under(rel, e.path))
			continue;	# a file, where there is a directory now
		kept = e :: kept;
	}
	if(ok < 0 && !had)
		return (nil, 0, path + ": no such file");
	for(; new != nil; new = tl new) {
		for(l := links; l != nil; l = tl l)
			if(under((hd new).path, hd l))
				break;
		if(l == nil) {
			kept = hd new :: kept;
			n++;
		}
	}
	for(; kept != nil; kept = tl kept)
		entries = hd kept :: entries;
	return (entries, n, nil);
}

# Whether a file's execute permission here is a person's choice, which
# core.filemode says as it does for git(1).  Said nowhere, it is, but on
# Windows, where the files other programs make are everyone's to execute:
# each would be committed as mode 755.
filemode(gitdir: string): int
{
	case str->tolower(config(gitdir, "core", "filemode")) {
	"false" or "no" or "off" or "0" =>
		return 0;
	"" =>
		return !onwindows();
	}
	return 1;
}

onwindows(): int
{
	fd := sys->open("/env/emuhost", Sys->OREAD);
	if(fd == nil)
		return 0;
	buf := array [32] of byte;
	n := sys->read(fd, buf, len buf);
	return n > 0 && strtrim(string buf[0:n]) == "Nt";
}

# new with the modes the index has for its files, 644 for one not there
oldmodes(new, entries: list of IndexEntry): list of IndexEntry
{
	old := Pmap.new();
	for(; entries != nil; entries = tl entries)
		old.add(ref hd entries);
	l: list of IndexEntry;
	for(; new != nil; new = tl new) {
		e := hd new;
		e.mode = 8r100644;
		o := old.find(e.path);
		if(o != nil && o.mode == 8r100755)
			e.mode = o.mode;
		l = e :: l;
	}
	for(; l != nil; l = tl l)
		new = hd l :: new;
	return new;
}

# path is dir, or in it
under(path, dir: string): int
{
	n := len dir;
	return n == 0 || path == dir || (len path > n && path[n] == '/' && path[0:n] == dir);
}

stagedir(gitdir, path, rel: string, new: list of IndexEntry, verbose: int): (list of IndexEntry, string)
{
	err: string;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sprint("open %s: %r", path));
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n < 0)
			return (nil, sprint("read %s: %r", path));
		if(n == 0)
			break;
		for(i := 0; i < n; i++) {
			name := dirs[i].name;
			if(name == ".git")
				continue;
			fpath := path + "/" + name;
			frel := name;
			if(rel != "")
				frel = rel + "/" + name;
			if(dirs[i].qid.qtype & Sys->QTDIR) {
				(ok, nil) := sys->stat(fpath + "/.git");
				if(ok < 0)	# not another repository
					(new, err) = stagedir(gitdir, fpath, frel, new, verbose);
			} else
				(new, err) = stagefile(gitdir, fpath, frel, new, verbose);
			if(err != nil)
				return (nil, err);
		}
	}
	return (new, nil);
}

stagefile(gitdir, path, rel: string, new: list of IndexEntry, verbose: int): (list of IndexEntry, string)
{
	(data, mode, err) := readfile(path);
	if(err != nil)
		return (nil, path + ": " + err);
	(h, werr) := writelooseobj(gitdir, OBJ_BLOB, data);
	if(werr != nil)
		return (nil, "write object of " + path + ": " + werr);
	if(verbose)
		sys->fprint(sys->fildes(2), "add %s (%s)\n", rel, h.hex()[:7]);
	return (IndexEntry(mode, h, rel) :: new, nil);
}

indexdiff(repo: ref Repo, entries: list of IndexEntry, tree: Hash): (int, string)
{
	(files, m, err) := treefiles(repo, tree);
	if(err != nil)
		return (0, err);
	n := 0;
	idx := Pmap.new();
	for(; entries != nil; entries = tl entries) {
		e := hd entries;
		idx.add(ref e);
		o := m.find(e.path);
		if(o == nil || o.mode != e.mode || !o.hash.eq(e.hash))
			n++;
	}
	for(; files != nil; files = tl files)
		if(idx.find((hd files).path) == nil)
			n++;
	return (n, nil);
}

# The work tree dir made commit new's tree, HEAD's being what it was made
# from; HEAD and the index are the caller's to change after.  The files of
# the old tree that the new has not are removed: they were left, untracked
# ever after.  Unless force, nothing is written over that is not
# committed: a change in the work tree or the index, or a file that is not
# tracked where the new tree has one; and this is asked before anything is
# written.
switchtree(repo: ref Repo, new: Hash, dir: string, force: int): string
{
	(nil, oldtree, err) := repo.headtree();
	if(err != nil && !force)
		return err;
	if(err != nil)
		oldtree = nullhash();
	newtree: Hash;
	(newtree, err) = repo.committree(new);
	if(err != nil)
		return err;
	olds, news: list of IndexEntry;
	oldm, newm: ref Pmap;
	(olds, oldm, err) = treefiles(repo, oldtree);
	if(err != nil)
		return err;
	(news, newm, err) = treefiles(repo, newtree);
	if(err != nil)
		return err;

	if(!force) {
		if(!oldtree.isnil()) {
			(clean, why) := isclean(repo, oldtree, dir);
			if(!clean)
				return "working tree is dirty (" + why + ")";
		}
		(entries, lerr) := loadindex(repo.path);
		if(lerr != nil)
			return "index: " + lerr;
		(n, derr) := indexdiff(repo, entries, oldtree);
		if(derr != nil)
			return derr;
		if(n > 0)
			return "there are staged changes that are not committed";
	}
	for(l := news; l != nil; l = tl l) {
		e := hd l;
		if(e.mode == 8r120000 || oldm.find(e.path) != nil)
			continue;
		(ok, d) := sys->stat(dir + "/" + e.path);
		if(ok >= 0) {
			if(d.qid.qtype & Sys->QTDIR) {
				if(e.mode != 8r160000 && (u := untracked(dir, e.path, oldm)) != nil)
					return u + " is not tracked and is in the way of " + e.path;
			} else if(!force && !filehash(dir + "/" + e.path).eq(e.hash))
				return e.path + " is not tracked and would be written over";
			continue;
		}
		for(i := 0; i < len e.path; i++)
			if(e.path[i] == '/') {
				(ok, d) = sys->stat(dir + "/" + e.path[0:i]);
				if(ok < 0)
					break;
				if((d.qid.qtype & Sys->QTDIR) == 0 && oldm.find(e.path[0:i]) == nil)
					return e.path[0:i] + " is not tracked and is in the way of " + e.path;
			}
	}

	for(l = olds; l != nil; l = tl l) {
		e := hd l;
		if(e.mode == 8r120000 || e.mode == 8r160000 || newm.find(e.path) != nil)
			continue;
		if((err = rmfile(dir, e.path)) != nil)
			return err;
	}
	for(l = news; l != nil; l = tl l) {
		e := hd l;
		o := oldm.find(e.path);
		if(!force && o != nil && o.mode == e.mode && o.hash.eq(e.hash))
			continue;
		mkdirp(dir + "/" + e.path);
		if(e.mode == 8r160000) {
			sys->create(dir + "/" + e.path, Sys->OREAD, Sys->DMDIR | 8r755);
			continue;
		}
		if((err = putblob(repo, TreeEntry(e.mode, e.path, e.hash), dir + "/" + e.path)) != nil)
			return err;
	}
	return nil;
}

# The first file in the directory path of the work tree that m has not
untracked(dir, path: string, m: ref Pmap): string
{
	fd := sys->open(dir + "/" + path, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return nil;
		for(i := 0; i < n; i++) {
			p := path + "/" + d[i].name;
			if(d[i].qid.qtype & Sys->QTDIR) {
				if((u := untracked(dir, p, m)) != nil)
					return u;
			} else if(m.find(p) == nil)
				return p;
		}
	}
}

# The work tree's file removed, and each directory that leaves empty
rmfile(dir, path: string): string
{
	(ok, nil) := sys->stat(dir + "/" + path);
	if(ok >= 0 && sys->remove(dir + "/" + path) < 0)
		return sprint("remove %s: %r", path);
	for(i := len path - 1; i > 0; i--)
		if(path[i] == '/' && sys->remove(dir + "/" + path[0:i]) < 0)
			break;
	return nil;
}

# The blob a file would be, or a nil hash if it cannot be read
filehash(path: string): Hash
{
	(data, nil, err) := readfile(path);
	if(err != nil)
		return nullhash();
	return hashobj(OBJ_BLOB, data);
}

# A file's bytes and its mode as a tree's entry has it
readfile(path: string): (array of byte, int, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, 0, sprint("%r"));
	(ok, dir) := sys->fstat(fd);
	if(ok < 0)
		return (nil, 0, sprint("%r"));
	if(dir.qid.qtype & Sys->QTDIR)
		return (nil, 0, "is a directory");
	if(dir.length > big MAXOBJ)
		return (nil, 0, "is too large");
	# (a device or a server's file has no length)
	data := array [int dir.length + 1] of byte;
	n := 0;
	while((r := sys->read(fd, data[n:], len data - n)) > 0) {
		n += r;
		if(n > MAXOBJ)
			return (nil, 0, "is too large");
		if(n == len data) {
			nd := array [2*n] of byte;
			nd[0:] = data;
			data = nd;
		}
	}
	if(r < 0)
		return (nil, 0, sprint("%r"));
	mode := 8r100644;
	if(dir.mode & 8r111)
		mode = 8r100755;
	return (data[0:n], mode, nil);
}

# =====================================================================
# Transport: Smart HTTP
# =====================================================================

discover(remoteurl: string): (list of Ref, list of string, string)
{
	(refs, caps, err) := advertised(remoteurl, "git-upload-pack");
	if(err != nil)
		err = "discover: " + err;
	return (refs, caps, err);
}

# The refs a remote says it has
advertised(remoteurl, service: string): (list of Ref, list of string, string)
{
	infourl := remoteurl;
	if(len infourl > 0 && infourl[len infourl - 1] == '/')
		infourl = infourl[0:len infourl - 1];
	(resp, err) := webclient->get(infourl + "/info/refs?service=" + service);
	if(err != nil)
		return (nil, nil, err);
	if(resp.statuscode != 200)
		return (nil, nil, sprint("HTTP %d", resp.statuscode));
	if(resp.body == nil || len resp.body == 0)
		return (nil, nil, "empty response");
	return parserefs(resp.body);
}

# "hash name" a packet, the first with a zero and what the server can do
# after its name.  A remote with nothing in it names "capabilities^{}".
parserefs(body: array of byte): (list of Ref, list of string, string)
{
	refs: list of Ref;
	caps: list of string;
	for(off := 0; off < len body; ) {
		n := 0;
		for(i := 0; i < 4; i++) {
			v := -1;
			if(off + i < len body)
				v = hexval(int body[off + i]);
			if(v < 0)
				return (nil, nil, "not a git server's answer");
			n = n << 4 | v;
		}
		if(n < 4) {	# a flush, or a delimiter
			off += 4;
			continue;
		}
		if(n > len body - off)
			return (nil, nil, "answer cut short");
		line := body[off + 4:off + n];
		off += n;
		for(i = 0; i < len line; i++)
			if(line[i] == byte 0)
				break;
		if(i < len line) {
			(nil, caps) = sys->tokenize(string line[i + 1:], " \n");
			line = line[0:i];
		}
		s := strtrim(string line);
		if(s == "" || s[0] == '#')
			continue;
		if(len s > 4 && s[0:4] == "ERR ")
			return (nil, nil, "remote: " + printable(s[4:]));
		(hex, name) := splitfirst(s, ' ');
		(h, err) := parsehash(hex);
		if(err != nil || len hex != HEXSIZE || name == "" || h.isnil())
			continue;
		refs = Ref(name, h) :: refs;
	}
	return (revrefs(refs), caps, nil);
}

# A remote's words as they may be shown: no control character but the
# ends of its lines
printable(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' && s[i] != '\n' && s[i] != '\r' && s[i] != '\t' || s[i] >= 16r7f && s[i] < 16ra0)
			s[i] = '?';
	return s;
}

# The commits and tags among a remote's branches and tags, and its HEAD,
# that repo has not, each once.  What a tag is of ("refs/tags/v1^{}") is
# not a ref to ask for, and the rest (a host's refs/pull) is not kept.
missing(repo: ref Repo, refs: list of Ref): list of Hash
{
	want: list of Hash;
	seen := Hset.new();
	for(; refs != nil; refs = tl refs) {
		r := hd refs;
		if(peeled(r.name) || (r.name != "HEAD" && !isprefix("refs/heads/", r.name) && !isprefix("refs/tags/", r.name)))
			continue;
		if(seen.add(r.hash, big 0) && !repo.hasobj(r.hash))
			want = r.hash :: want;
	}
	return want;
}

isprefix(p, s: string): int
{
	return len s > len p && s[0:len p] == p;
}

fetchpack(remoteurl: string, want: list of Hash,
	  have: list of Hash, outpath: string): string
{
	if(want == nil)
		return "nothing to fetch";

	u := url->makeurl(remoteurl);
	if(u == nil)
		return "bad url";

	host := u.host;
	port := u.port;
	if(port == nil || port == "") {
		if(u.scheme == Url->HTTPS)
			port = "443";
		else
			port = "80";
	}
	addr := "tcp!" + host + "!" + port;

	fd: ref Sys->FD;
	ferr: string;
	if(u.scheme == Url->HTTPS) {
		(fd, ferr) = webclient->tlsdial(addr, host);
		if(ferr != nil)
			return "connect: " + ferr;
	} else {
		c := dial->dial(addr, nil);
		if(c == nil)
			return sprint("dial %s: %r", addr);
		fd = c.dfd;
	}

	path := u.pstart + u.path;
	if(path == nil || path == "")
		path = "/";
	if(len path > 0 && path[len path - 1] == '/')
		path = path[0:len path - 1];
	path += "/git-upload-pack";

	# Build request body with pkt-lines
	reqbody: list of array of byte;
	reqsize := 0;

	first := 1;
	for(wl := want; wl != nil; wl = tl wl) {
		h := hd wl;
		line: string;
		if(first) {
			line = "want " + h.hex() + " side-band-64k ofs-delta\n";
			first = 0;
		} else {
			line = "want " + h.hex() + "\n";
		}
		pkt := mkpktline(array of byte line);
		reqbody = pkt :: reqbody;
		reqsize += len pkt;
	}

	fl := array of byte "0000";
	reqbody = fl :: reqbody;
	reqsize += 4;

	for(hl := have; hl != nil; hl = tl hl) {
		h := hd hl;
		line := "have " + h.hex() + "\n";
		pkt := mkpktline(array of byte line);
		reqbody = pkt :: reqbody;
		reqsize += len pkt;
	}

	donepkt := mkpktline(array of byte "done\n");
	reqbody = donepkt :: reqbody;
	reqsize += len donepkt;

	reqbody = fl :: reqbody;
	reqsize += 4;

	# Reverse and concatenate body chunks
	body := array [reqsize] of byte;
	boff := reqsize;
	for(bl := reqbody; bl != nil; bl = tl bl) {
		chunk := hd bl;
		boff -= len chunk;
		copybytes(body, boff, chunk, 0, len chunk);
	}

	# Send HTTP request
	req := "POST " + path + " HTTP/1.1\r\n";
	req += "Host: " + host + "\r\n";
	req += "Content-Type: application/x-git-upload-pack-request\r\n";
	req += "Content-Length: " + string reqsize + "\r\n";
	req += "User-Agent: Infernode-git/1.0\r\n";
	req += "\r\n";
	reqhdr := array of byte req;

	if(sys->write(fd, reqhdr, len reqhdr) != len reqhdr)
		return "write request header failed";
	if(sys->write(fd, body, len body) != len body)
		return "write request body failed";

	# Read HTTP response headers
	hdrbuf := array [32768] of byte;
	hlen := 0;
	headersdone := 0;
	while(!headersdone && hlen < len hdrbuf) {
		n := sys->read(fd, hdrbuf[hlen:hlen+1], 1);
		if(n <= 0)
			break;
		hlen++;
		if(hlen >= 4 && hdrbuf[hlen-4] == byte '\r' && hdrbuf[hlen-3] == byte '\n'
		   && hdrbuf[hlen-2] == byte '\r' && hdrbuf[hlen-1] == byte '\n')
			headersdone = 1;
	}

	if(!headersdone)
		return "incomplete HTTP response headers";

	hdrstr := string hdrbuf[0:hlen];
	(statusline, nil) := splitline(hdrstr);
	(nil, sfields) := sys->tokenize(statusline, " ");
	if(sfields == nil || tl sfields == nil)
		return "bad HTTP status line";
	code := int hd tl sfields;
	if(code != 200)
		return sprint("HTTP %d", code);

	# Detect chunked transfer encoding
	chunked := 0;
	lhdr := str->tolower(hdrstr);
	if(contains(lhdr, "transfer-encoding: chunked"))
		chunked = 1;

	br := ref BodyReader(fd, chunked, 0, 0, 0);

	# Read pack data from sideband-multiplexed pkt-line stream
	ofd := sys->create(outpath, Sys->OWRITE, 8r644);
	if(ofd == nil)
		return sprint("create %s: %r", outpath);

	# First, read the NAK line
	(nil, nakerr) := bpktread(br);
	if(nakerr != nil)
		return "reading NAK: " + nakerr;

	for(;;) {
		(pdata, perr) := bpktread(br);
		if(perr != nil)
			return "pack read: " + perr;
		if(pdata == nil)
			break;
		if(len pdata == 0)
			continue;

		band := int pdata[0];
		case band {
		1 =>
			if(len pdata > 1) {
				d := pdata[1:];
				if(sys->write(ofd, d, len d) != len d)
					return "write pack data failed";
			}
		2 =>
			if(len pdata > 1)
				sys->fprint(stderr, "%s", printable(string pdata[1:]));
		3 =>
			if(len pdata > 1)
				return "remote: " + printable(string pdata[1:]);
		'A' =>
			# git says it again when two of our branches are at
			# the one commit, as they are in a new clone
			if(len pdata < 4 || string pdata[0:4] != "ACK ")
				return sprint("unknown sideband channel %d", band);
		* =>
			return sprint("unknown sideband channel %d", band);
		}
	}

	return nil;
}

mkpktline(data: array of byte): array of byte
{
	pktlen := len data + 4;
	hdr := sprint("%04x", pktlen);
	hdrbytes := array of byte hdr;
	result := array [pktlen] of byte;
	copybytes(result, 0, hdrbytes, 0, 4);
	copybytes(result, 4, data, 0, len data);
	return result;
}

# =====================================================================
# String Helpers
# =====================================================================

splitline(s: string): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == '\n')
			return (s[0:i], s[i+1:]);
		if(s[i] == '\r' && i+1 < len s && s[i+1] == '\n')
			return (s[0:i], s[i+2:]);
	}
	return (s, "");
}

splitfirst(s: string, sep: int): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == sep)
			return (s[0:i], s[i+1:]);
	}
	return (s, "");
}

contains(s, sub: string): int
{
	slen := len s;
	sublen := len sub;
	if(sublen > slen)
		return 0;
	for(i := 0; i <= slen - sublen; i++) {
		if(s[i:i+sublen] == sub)
			return 1;
	}
	return 0;
}

# =====================================================================
# Byte Order Helpers
# =====================================================================

getbe32(buf: array of byte, off: int): int
{
	return (int buf[off] << 24) |
	       (int buf[off+1] << 16) |
	       (int buf[off+2] << 8) |
	       int buf[off+3];
}

getbe64(buf: array of byte, off: int): big
{
	return (big getbe32(buf, off) << 32) |
	       (big getbe32(buf, off+4) & big 16rffffffff);
}

putbe32(buf: array of byte, off: int, v: int)
{
	buf[off]   = byte (v >> 24);
	buf[off+1] = byte (v >> 16);
	buf[off+2] = byte (v >> 8);
	buf[off+3] = byte v;
}

# =====================================================================
# List Helpers
# =====================================================================

revhashes(l: list of Hash): list of Hash
{
	r: list of Hash;
	for(; l != nil; l = tl l)
		r = (hd l) :: r;
	return r;
}

revrefs(l: list of Ref): list of Ref
{
	r: list of Ref;
	for(; l != nil; l = tl l)
		r = (hd l) :: r;
	return r;
}

# =====================================================================
# Shared Helpers (exported)
# =====================================================================

findgitdir(dir: string): string
{
	for(depth := 0; depth < 20; depth++) {
		gitdir := dir + "/.git";
		(n, nil) := sys->stat(gitdir);
		if(n >= 0)
			return gitdir;
		dir = dir + "/..";
	}
	return nil;
}

getremoteurl(gitdir, remote: string): string
{
	return config(gitdir, "remote \"" + remote + "\"", "url");
}

# What .git/config has for key in section, the last if there are several
config(gitdir, section, key: string): string
{
	bio := bufio->open(gitdir + "/config", Bufio->OREAD);
	if(bio == nil)
		return nil;
	val: string;
	insection := 0;
	while((line := bio.gets('\n')) != nil) {
		line = strtrim(line);
		if(len line > 0 && line[0] == '[') {
			insection = line == "[" + section + "]";
			continue;
		}
		if(!insection)
			continue;
		(k, v) := splitfirst(line, '=');
		if(str->tolower(strtrim(k)) == key)
			val = cfgvalue(strtrim(v));
	}
	return val;
}

# a value without its quotes, and without the comment after it
cfgvalue(s: string): string
{
	v := "";
	quoted := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '"')
			quoted = !quoted;
		else if(c == '\\' && i + 1 < len s) {
			c = s[++i];
			case c {
			'n' => c = '\n';
			't' => c = '\t';
			}
			v[len v] = c;
		} else if((c == '#' || c == ';') && !quoted)
			return strtrim(v);
		else
			v[len v] = c;
	}
	return v;
}

# The repository a path of the work tree is in: its .git, the work tree's
# root, and the path from there ("" for the root itself).  The path was
# taken as it was given, so what was named from a directory of the work
# tree, or from /, was staged under another name than its own.
repopath(path: string): (string, string, string, string)
{
	abs := names->cleanname(names->rooted(workdir->init(), path));
	for(i := len abs; i >= 0; i--) {
		if(i < len abs && abs[i] != '/')
			continue;
		root := abs[0:i];
		(ok, d) := sys->stat(root + "/.git");
		if(ok < 0)
			continue;
		if((d.mode & Sys->DMDIR) == 0)
			return (nil, nil, nil, root + "/.git is not a directory: a linked work tree is not supported");
		rel := "";
		if(i < len abs)
			rel = abs[i+1:];
		return (root + "/.git", root, rel, nil);
	}
	return (nil, nil, nil, "not a git repository");
}

# A ref's name as git's check-ref-format has it, and under refs/: no
# component empty, beginning with a dot or ending ".lock"; no "..", no
# control character, blank, ~ ^ : ? * [ or backslash, no "@{"; not ending
# with a slash or a dot.  A ref is a file of its name under .git, and the
# names come from remotes, from HEAD and from callers.
validrefname(name: string): int
{
	n := len name;
	if(n < 6 || name[0:5] != "refs/" || name[n-1] == '/' || name[n-1] == '.')
		return 0;
	start := 0;
	for(i := 0; i <= n; i++) {
		if(i == n || name[i] == '/') {
			if(i == start || name[start] == '.')
				return 0;
			if(i - start >= 5 && name[i-5:i] == ".lock")
				return 0;
			start = i + 1;
			continue;
		}
		c := name[i];
		if(c <= ' ' || c == 16r7f || c == '~' || c == '^' || c == ':' ||
		   c == '?' || c == '*' || c == '[' || c == '\\')
			return 0;
		if(i + 1 < n && ((c == '.' && name[i+1] == '.') || (c == '@' && name[i+1] == '{')))
			return 0;
	}
	return 1;
}

# HEAD, FETCH_HEAD, ORIG_HEAD: a file of .git itself
pseudoref(name: string): int
{
	if(name == nil || name == "")
		return 0;
	for(i := 0; i < len name; i++)
		if(!((name[i] >= 'A' && name[i] <= 'Z') || name[i] == '_'))
			return 0;
	return 1;
}

# The name was joined to gitdir and created whatever it was: a remote's
# "refs/heads/../../../x", stored as its tracking ref, was a file outside
# the repository holding the remote's hash.  Nothing said a write failed.
writeref(gitdir, name: string, h: Hash): string
{
	if(!validrefname(name))
		return "invalid ref name";
	path := gitdir + "/" + name;
	mkdirp(path);
	return replacefile(gitdir, name, array of byte (h.hex() + "\n"));
}

# A new ref, not one there is, nor one that is a directory of another or
# in one: a packed ref has no file to be in the way
newref(repo: ref Repo, name: string, h: Hash): string
{
	if(!validrefname(name))
		return "invalid ref name";
	for(l := repo.listrefs(); l != nil; l = tl l) {
		(n, nil) := hd l;
		if(n == name || isprefix(n + "/", name) || isprefix(name + "/", n))
			return n + " already exists";
	}
	return writeref(repo.path, name, h);
}

# A ref removed, from packed-refs too: one there was refused as no file,
# and one with a file of its own went back to what was packed
removeref(gitdir, name: string): string
{
	if(!validrefname(name))
		return "invalid ref name";
	if((err := unpackref(gitdir, name)) != nil)
		return err;
	path := gitdir + "/" + name;
	(ok, nil) := sys->stat(path);
	if(ok >= 0 && sys->remove(path) < 0)
		return sprint("cannot remove %s: %r", name);
	# the directories it leaves empty, but not refs/heads and its kind
	top := 0;
	for(i := 0; i < len name && top < 2; i++)
		if(name[i] == '/')
			top++;
	for(k := len name - 1; k >= i; k--)
		if(name[k] == '/' && sys->remove(gitdir + "/" + name[0:k]) < 0)
			break;
	return nil;
}

unpackref(gitdir, name: string): string
{
	path := gitdir + "/packed-refs";
	(ok, nil) := sys->stat(path);
	if(ok < 0)
		return nil;
	(data, nil, err) := readfile(path);
	if(err != nil)
		return "cannot read packed-refs: " + err;
	bio := bufio->aopen(data);
	kept := "";
	found := 0;
	mine := 0;	# the line before is name's
	while((line := bio.gets('\n')) != nil) {
		if(mine && line[0] == '^')
			continue;
		(nil, n) := splitfirst(strtrim(line), ' ');
		mine = n == name && line[0] != '#';
		if(mine)
			found = 1;
		else
			kept += line;
	}
	bio = nil;
	if(!found)
		return nil;
	return replacefile(gitdir, "packed-refs", array of byte kept);
}

# A file of gitdir written beside itself and then put in its place
replacefile(gitdir, name: string, data: array of byte): string
{
	path := gitdir + "/" + name;
	fd := sys->create(path + ".lock", Sys->OWRITE|Sys->OEXCL, 8r644);
	if(fd == nil)
		return sprint("cannot create %s.lock: %r", name);
	if(sys->write(fd, data, len data) != len data) {
		err := sprint("cannot write %s.lock: %r", name);
		sys->remove(path + ".lock");
		return err;
	}
	d := sys->nulldir;
	(nil, d.name) = str->splitr(name, "/");
	if(sys->fwstat(fd, d) < 0) {
		# not every file system renames onto a name in use; and an
		# empty directory may be there, that branches now gone were in
		sys->remove(path);
		if(sys->fwstat(fd, d) < 0)
			return sprint("cannot rename %s.lock: %r", name);
	}
	return nil;
}

writesymref(gitdir, name, target: string): string
{
	if(!pseudoref(name) && !validrefname(name))
		return "invalid ref name";
	if(!validrefname(target))
		return "invalid ref name";
	return replacefile(gitdir, name, array of byte ("ref: " + target + "\n"));
}

mkdirp(filepath: string)
{
	for(i := 1; i < len filepath; i++)
		if(filepath[i] == '/')
			sys->create(filepath[:i], Sys->OREAD, Sys->DMDIR | 8r755);
}

copyfile(src, dst: string)
{
	copyfilee(src, dst);
}

copyfilee(src, dst: string): string
{
	sfd := sys->open(src, Sys->OREAD);
	if(sfd == nil)
		return sprint("open: %r");
	dfd := sys->create(dst, Sys->OWRITE, 8r644);
	if(dfd == nil)
		return sprint("create: %r");
	buf := array [8192] of byte;
	for(;;) {
		n := sys->read(sfd, buf, len buf);
		if(n < 0)
			return sprint("read: %r");
		if(n == 0)
			break;
		if(sys->write(dfd, buf[:n], n) != n)
			return sprint("write: %r");
	}
	return nil;
}

strtrim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

inlist(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

# The pack at packpath and the index beside it (indexpack's: the same
# name, .idx) installed under the pack's own checksum.  packname is not
# used: the index was looked for at objects/pack/packname.idx, wherever
# the pack was, and when it was not there the pack was installed without
# one, its objects never found, and nothing said so.
renamepak(gitdir, packpath, nil: string): string
{
	if(len packpath < 6 || packpath[len packpath - 5:] != ".pack")
		return "not a pack: its name does not end .pack";
	pfd := sys->open(packpath, Sys->OREAD);
	if(pfd == nil)
		return sprint("cannot open the fetched pack: %r");
	sys->seek(pfd, big -20, Sys->SEEKEND);
	sha := array [20] of byte;
	if(sys->read(pfd, sha, 20) != 20)
		return "the fetched pack is too short";
	pfd = nil;

	packhex := "";
	for(i := 0; i < 20; i++)
		packhex += sprint("%02x", int sha[i]);

	newpackpath := gitdir + "/objects/pack/pack-" + packhex + ".pack";
	newidxpath := gitdir + "/objects/pack/pack-" + packhex + ".idx";
	oldidxpath := packpath[0:len packpath - 5] + ".idx";

	err := copyfilee(oldidxpath, newidxpath);
	if(err == nil)
		err = copyfilee(packpath, newpackpath);
	if(err != nil) {
		sys->remove(newidxpath);
		sys->remove(newpackpath);
		return "cannot install the fetched pack: " + err;
	}
	sys->remove(packpath);
	sys->remove(oldidxpath);
	return nil;
}

# A remote's branches as this repository's tracking refs, its tags as
# tags.  The names are the remote's: one that is no ref's name is left
# out and counted (as git ignores a ref with a broken name), and the
# answer says how many were; a write that fails is the answer too.
# "refs/tags/v1^{}" is what tag v1 points at, not a ref.
updaterefs(gitdir, remote: string, refs: list of Ref, verbose: int): string
{
	if(remote == nil || !validrefname("refs/remotes/" + remote + "/x") ||
	   !validtreename(remote))
		return "invalid remote name";
	bad := 0;
	err: string;
	for(rl := refs; rl != nil; rl = tl rl) {
		r := hd rl;
		name := r.name;

		if(name == "HEAD" || peeled(name))
			continue;

		refname: string;
		if(len name > 11 && name[:11] == "refs/heads/")
			refname = "refs/remotes/" + remote + "/" + name[11:];
		else if(len name > 10 && name[:10] == "refs/tags/")
			refname = name;
		else
			continue;
		if(!validrefname(name) || !validrefname(refname)) {
			bad++;
			continue;
		}
		werr := writeref(gitdir, refname, r.hash);
		if(werr != nil) {
			if(err == nil)
				err = werr;
			continue;
		}
		if(verbose)
			sys->fprint(stderr, "  -> %s\n", refname);
	}
	if(err == nil && bad > 0)
		err = sprint("%d ref(s) with unsafe names ignored", bad);
	return err;
}

peeled(name: string): int
{
	return len name > 3 && name[len name - 3:] == "^{}";
}

isancestor(repo: ref Repo, ancestor, descendant: Hash): int
{
	if(ancestor.eq(descendant))
		return 1;

	queue: list of Hash = descendant :: nil;
	seen := Hset.new();

	while(queue != nil) {
		hash := hd queue;
		queue = tl queue;

		if(!seen.add(hash, big 0))
			continue;

		(otype, data, err) := repo.readobj(hash);
		if(err != nil || otype != OBJ_COMMIT)
			continue;

		(commit, cperr) := parsecommit(data);
		if(cperr != nil || commit == nil)
			continue;

		for(pl := commit.parents; pl != nil; pl = tl pl) {
			if((hd pl).eq(ancestor))
				return 1;
			queue = (hd pl) :: queue;
		}
	}
	return 0;
}

# =====================================================================
# Write Path (exported)
# =====================================================================

zcompress(input: array of byte): (array of byte, string)
{
	rq := deflate->start("z");
	out: list of array of byte;
	total := 0;
	inoff := 0;

	for(;;) {
		pick m := <-rq {
		Start =>
			;
		Fill =>
			buf := m.buf;
			n := len input - inoff;
			if(n > len buf)
				n = len buf;
			for(k := 0; k < n; k++)
				buf[k] = input[inoff + k];
			inoff += n;
			m.reply <-= n;
		Result =>
			if(len m.buf > 0) {
				chunk := array [len m.buf] of byte;
				copybytes(chunk, 0, m.buf, 0, len m.buf);
				out = chunk :: out;
				total += len chunk;
			}
			m.reply <-= 0;
		Finished =>
			return (concatbytes(out, total), nil);
		Error =>
			return (nil, "deflate: " + m.e);
		}
	}
}

writelooseobj(repopath: string, otype: int, data: array of byte): (Hash, string)
{
	h := hashobj(otype, data);
	hexstr := h.hex();
	objdir := repopath + "/objects/" + hexstr[0:2];
	(rc, nil) := sys->stat(objdir + "/" + hexstr[2:]);
	if(rc >= 0)
		return (h, nil);

	# Build raw object: "type size\0" + data
	hdrstr := typename(otype) + " " + string len data;
	hdrbytes := array of byte hdrstr;
	raw := array [len hdrbytes + 1 + len data] of byte;
	copybytes(raw, 0, hdrbytes, 0, len hdrbytes);
	raw[len hdrbytes] = byte 0;
	copybytes(raw, len hdrbytes + 1, data, 0, len data);

	(compressed, cerr) := zcompress(raw);
	if(cerr != nil)
		return (nullhash(), cerr);

	# Written under another name and given its own once it is whole: one
	# cut short was there ever after, as an object that cannot be read
	sys->create(objdir, Sys->OREAD, Sys->DMDIR | 8r755);
	tmp := sprint("%s/tmp_obj_%d_%d", objdir, sys->pctl(0, nil), sys->millisec());
	fd := sys->create(tmp, Sys->OWRITE|Sys->OEXCL, 8r444);
	if(fd == nil)
		return (nullhash(), sprint("create %s: %r", tmp));
	err: string;
	if(sys->write(fd, compressed, len compressed) != len compressed)
		err = sprint("write %s: %r", tmp);
	else {
		d := sys->nulldir;
		d.name = hexstr[2:];
		if(sys->fwstat(fd, d) < 0) {
			err = sprint("rename %s: %r", tmp);
			(rc, nil) = sys->stat(objdir + "/" + hexstr[2:]);
			if(rc >= 0)	# another writer's of the same
				err = nil;
			sys->remove(tmp);
		}
		return (h, err);
	}
	sys->remove(tmp);
	return (nullhash(), err);
}

encodetree(entries: array of TreeEntry): array of byte
{
	# Calculate total size
	total := 0;
	for(i := 0; i < len entries; i++) {
		modestr := sprint("%o", entries[i].mode);
		total += len array of byte modestr + 1 + len array of byte entries[i].name + 1 + SHA1SIZE;
	}

	data := array [total] of byte;
	off := 0;
	for(i = 0; i < len entries; i++) {
		modestr := sprint("%o", entries[i].mode);
		mb := array of byte modestr;
		copybytes(data, off, mb, 0, len mb);
		off += len mb;
		data[off++] = byte ' ';
		nb := array of byte entries[i].name;
		copybytes(data, off, nb, 0, len nb);
		off += len nb;
		data[off++] = byte 0;
		copybytes(data, off, entries[i].hash.a, 0, SHA1SIZE);
		off += SHA1SIZE;
	}

	return data;
}

# git's order: by the names' bytes, a directory's as though it ended with
# a slash ("a.c" is before the directory "a", "a0" after it).  They were
# sorted by the names alone, which made a tree git calls corrupt, and in
# which it does not find what is there.
sorttreeentries(entries: array of TreeEntry)
{
	treesort(entries, array [len entries] of TreeEntry);
}

treesort(a, b: array of TreeEntry)
{
	n := len a;
	if(n < 2)
		return;
	m := n/2;
	treesort(a[0:m], b[0:m]);
	treesort(a[m:], b[m:]);
	b[0:] = a;
	i := 0;
	j := m;
	for(k := 0; k < n; k++)
		if(j >= n || (i < m && treekey(b[i]) <= treekey(b[j])))
			a[k] = b[i++];
		else
			a[k] = b[j++];
}

treekey(e: TreeEntry): string
{
	if(e.mode == 8r40000)
		return e.name + "/";
	return e.name;
}

# =====================================================================
# Index (exported)
# =====================================================================

# What is staged is kept in .git/inferno-index, "mode hash path" a line.
# It was kept in .git/index, which is git's own index, binary (DIRC): in
# a repository a host's git shares (any under /n/local), an add replaced
# git's index with this list of what was staged alone, so git found the
# index corrupt, and a commit removed it.  git's index is now left
# alone; one in this format there, left by an older InferNode, is read
# and then retired.
STAGEFILE: con "/inferno-index";

# With nothing staged, the index is HEAD's tree, as git's is: a commit
# is made of the whole index, so one begun from an empty index (none
# yet, or cleared by the commit before) was made of the files added for
# it alone, and every other file in the tree was gone from it.
headindex(repopath: string): (list of IndexEntry, string)
{
	(repo, err) := openrepo(repopath);
	if(err != nil)
		return (nil, err);
	(nil, tree, terr) := repo.headtree();
	if(terr != nil)
		return (nil, terr);
	if(tree.isnil())
		return (nil, nil);	# no commit yet: nothing in the tree
	rev: list of IndexEntry;
	(rev, err) = treeindex(repo, tree, "", nil);
	if(err != nil)
		return (nil, err);
	result: list of IndexEntry;
	for(; rev != nil; rev = tl rev)
		result = hd rev :: result;
	return (result, nil);
}

# The files of tree h under prefix, prepended to acc in reverse
treeindex(repo: ref Repo, h: Hash, prefix: string, acc: list of IndexEntry): (list of IndexEntry, string)
{
	if(h.hex() == EMPTYTREE)	# it need not be stored
		return (acc, nil);
	(otype, data, err) := repo.readobj(h);
	if(err != nil)
		return (nil, "tree " + h.hex() + ": " + err);
	if(otype != OBJ_TREE)
		return (nil, "tree " + h.hex() + ": not a tree");
	(ents, perr) := parsetree(data);
	if(perr != nil)
		return (nil, "tree " + h.hex() + ": " + perr);
	for(i := 0; i < len ents; i++) {
		te := ents[i];
		path := prefix + te.name;
		if(te.mode == 8r40000) {
			(acc, err) = treeindex(repo, te.hash, path + "/", acc);
			if(err != nil)
				return (nil, err);
			continue;
		}
		e: IndexEntry;
		e.mode = te.mode;
		e.hash = te.hash;
		e.path = path;
		acc = e :: acc;
	}
	return (acc, nil);
}

# The trees of an index written, and the root's hash given.  No entries
# are the empty tree.
writetree(repopath: string, entries: list of IndexEntry): (Hash, string)
{
	n := 0;
	for(l := entries; l != nil; l = tl l)
		n++;
	a := array [n] of TreeEntry;
	for(l = entries; l != nil; l = tl l) {
		e := hd l;
		if(!validpath(e.path))
			return (nullhash(), sprint("%q is not a path git keeps", e.path));
		a[--n] = TreeEntry(e.mode, e.path, e.hash);
	}
	treesort(a, array [len a] of TreeEntry);
	return writetrees(repopath, a, 0);
}

# a: paths in order, those of one directory, whose name is their first
# skip characters
writetrees(repopath: string, a: array of TreeEntry, skip: int): (Hash, string)
{
	rev: list of TreeEntry;
	n := 0;
	used := Pmap.new();
	for(i := 0; i < len a; ) {
		(first, rest) := splitfirst(a[i].name[skip:], '/');
		e := TreeEntry(a[i].mode, first, a[i].hash);
		if(rest == "")
			i++;
		else {
			pre := a[i].name[0:skip] + first + "/";
			for(j := i; j < len a && isprefix(pre, a[j].name); j++)
				;
			(h, err) := writetrees(repopath, a[i:j], len pre);
			if(err != nil)
				return (h, err);
			e = TreeEntry(8r40000, first, h);
			i = j;
		}
		if(used.find(first) != nil)
			return (nullhash(), a[i-1].name[0:skip] + first + " is in the index twice");
		used.add(ref IndexEntry(0, e.hash, first));
		rev = e :: rev;
		n++;
	}
	ents := array [n] of TreeEntry;
	for(; rev != nil; rev = tl rev)
		ents[--n] = hd rev;
	sorttreeentries(ents);
	return writelooseobj(repopath, OBJ_TREE, encodetree(ents));
}

# The index at path is git's own (binary), not a list of ours
gitsindex(path: string): int
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return 0;
	b := array[4] of byte;
	return sys->read(fd, b, 4) == 4 && string b == "DIRC";
}

loadindex(repopath: string): (list of IndexEntry, string)
{
	path := repopath + STAGEFILE;
	(ok, nil) := sys->stat(path);
	if(ok < 0) {
		path = repopath + "/index";
		(ok, nil) = sys->stat(path);
		if(ok < 0 || gitsindex(path))
			return headindex(repopath);
	}
	(data, nil, rerr) := readfile(path);
	if(rerr != nil)
		return (nil, sprint("cannot read %s: %s", path, rerr));
	bio := bufio->aopen(data);

	rev: list of IndexEntry;
	for(n := 1; (line := bio.gets('\n')) != nil; n++) {
		if(line[len line - 1] == '\n')
			line = line[0:len line - 1];
		# Format: "mode hash path"
		(modestr, r2) := splitfirst(line, ' ');
		(hashstr, name) := splitfirst(r2, ' ');
		(h, err) := parsehash(hashstr);
		if(err != nil || len hashstr != HEXSIZE || !validpath(name))
			return (nil, sprint("%s: line %d is not an entry", path, n));
		rev = IndexEntry(parseoctal(modestr), h, name) :: rev;
	}
	entries: list of IndexEntry;
	for(; rev != nil; rev = tl rev)
		entries = hd rev :: entries;
	return (entries, nil);
}

# Every component of a path is a name a tree may have
validpath(path: string): int
{
	start := 0;
	for(i := 0; i <= len path; i++)
		if(i == len path || path[i] == '/') {
			if(!validtreename(path[start:i]))
				return 0;
			start = i + 1;
		}
	return 1;
}

saveindex(repopath: string, entries: list of IndexEntry): string
{
	s := "";
	for(el := entries; el != nil; el = tl el) {
		e := hd el;
		if(!validpath(e.path))
			return sprint("%q is not a path git keeps", e.path);
		s += sprint("%06o", e.mode) + " " + e.hash.hex() + " " + e.path + "\n";
	}

	if((err := replacefile(repopath, STAGEFILE[1:], array of byte s)) != nil)
		return err;
	retireoldindex(repopath);
	return nil;
}

clearindex(repopath: string): string
{
	(ok, nil) := sys->stat(repopath + STAGEFILE);
	if(ok >= 0 && sys->remove(repopath + STAGEFILE) < 0)
		return sprint("remove index: %r");
	retireoldindex(repopath);
	return nil;
}

# An index of ours in git's place, from before: gone, its entries now
# in STAGEFILE.  git's own is never touched.
retireoldindex(repopath: string)
{
	p := repopath + "/index";
	(ok, nil) := sys->stat(p);
	if(ok >= 0 && !gitsindex(p))
		sys->remove(p);
}

parseoctal(s: string): int
{
	v := 0;
	for(i := 0; i < len s; i++) {
		c := s[i] - '0';
		if(c < 0 || c > 7)
			break;
		v = (v << 3) | c;
	}
	return v;
}

# =====================================================================
# Working Tree Comparison
# =====================================================================

EMPTYTREE: con "4b825dc642cb6eb9a060e54bf8d69288fbee4904";

isclean(repo: ref Repo, treehash: Hash, workdir: string): (int, string)
{
	(otype, data, err) := repo.readobj(treehash);
	if(err != nil) {
		# The empty tree need not be stored.  Any other tree that
		# cannot be read was taken for clean, and what followed (a
		# checkout, a merge) wrote over the work tree unlooked at.
		if(treehash.hex() == EMPTYTREE)
			return (1, nil);
		return (0, "cannot read the tree to compare: " + err);
	}
	if(otype != OBJ_TREE)
		return (0, "not a tree object");

	(entries, perr) := parsetree(data);
	if(perr != nil)
		return (0, "parse tree: " + perr);

	for(i := 0; i < len entries; i++) {
		e := entries[i];
		fpath := workdir + "/" + e.name;

		if(e.mode == 8r40000) {
			# Directory — recurse
			(clean, reason) := isclean(repo, e.hash, fpath);
			if(!clean)
				return (0, reason);
			continue;
		}

		if(e.mode == 8r120000 || e.mode == 8r160000)
			continue;	# a symbolic link, another repository

		(fdata, nil, ferr) := readfile(fpath);
		if(ferr != nil) {
			(rc, nil) := sys->stat(fpath);
			if(rc < 0)
				return (0, "deleted: " + e.name);
			return (0, e.name + ": " + ferr);
		}
		if(!hashobj(OBJ_BLOB, fdata).eq(e.hash))
			return (0, "modified: " + e.name);
	}
	return (1, nil);
}

# =====================================================================
# Object Enumeration for Push
# =====================================================================

enumobjects(repo: ref Repo, want, have: list of Hash): (list of ref ObjRef, string)
{
	seen := Hset.new();
	for(; have != nil; have = tl have)
		seen.add(hd have, big 0);

	objects: list of ref ObjRef;
	queue := want;
	while(queue != nil) {
		hash := hd queue;
		queue = tl queue;
		if(!seen.add(hash, big 0))
			continue;

		# one that cannot be read was left out, and a pack without it sent
		(otype, data, err) := repo.readobj(hash);
		if(err != nil)
			return (nil, err);
		objects = ref ObjRef(hash, otype, data) :: objects;

		case otype {
		OBJ_COMMIT =>
			(commit, cerr) := parsecommit(data);
			if(cerr != nil)
				return (nil, "commit " + hash.hex() + ": " + cerr);
			for(pl := commit.parents; pl != nil; pl = tl pl)
				queue = (hd pl) :: queue;
			queue = commit.tree :: queue;
		OBJ_TREE =>
			(entries, terr) := parsetree(data);
			if(terr != nil)
				return (nil, "tree " + hash.hex() + ": " + terr);
			for(i := 0; i < len entries; i++)
				if(entries[i].mode != 8r160000)	# another repository's
					queue = entries[i].hash :: queue;
		OBJ_TAG =>
			(tag, gerr) := parsetag(data);
			if(gerr != nil)
				return (nil, "tag " + hash.hex() + ": " + gerr);
			queue = tag.obj :: queue;
		}
	}
	return (objects, nil);
}

# =====================================================================
# Pack File Writing
# =====================================================================

writepack(objects: list of ref ObjRef): (array of byte, string)
{
	# Count objects
	nobj := 0;
	for(ol := objects; ol != nil; ol = tl ol)
		nobj++;

	# Build pack: header + objects + SHA-1 trailer
	# First pass: compress all objects and calculate total size
	hdrs: list of array of byte;
	comps: list of array of byte;
	datasize := 0;

	for(ol = objects; ol != nil; ol = tl ol) {
		obj := hd ol;

		# Build varint header: (type<<4 | size_low4), continuation bytes
		size := len obj.data;
		hdr := packvarint(obj.otype, size);

		# Compress object data
		(compressed, cerr) := zcompress(obj.data);
		if(cerr != nil)
			return (nil, "compress: " + cerr);

		hdrs = hdr :: hdrs;
		comps = compressed :: comps;
		datasize += len hdr + len compressed;
	}

	# Total: 12-byte header + objects + 20-byte SHA-1
	total := 12 + datasize + SHA1SIZE;
	pack := array [total] of byte;
	off := 0;

	# Header: "PACK" + version 2 + nobj
	pack[off++] = byte 'P';
	pack[off++] = byte 'A';
	pack[off++] = byte 'C';
	pack[off++] = byte 'K';
	putbe32(pack, off, 2);
	off += 4;
	putbe32(pack, off, nobj);
	off += 4;

	# Objects
	hl := hdrs;
	cl := comps;
	while(hl != nil) {
		h := hd hl;
		c := hd cl;
		copybytes(pack, off, h, 0, len h);
		off += len h;
		copybytes(pack, off, c, 0, len c);
		off += len c;
		hl = tl hl;
		cl = tl cl;
	}

	# SHA-1 trailer
	digest := array [SHA1SIZE] of byte;
	keyring->sha1(pack, off, digest, nil);
	copybytes(pack, off, digest, 0, SHA1SIZE);

	return (pack, nil);
}

# Encode pack object header: type in bits 6-4 of first byte, size varint
packvarint(otype, size: int): array of byte
{
	buf := array [10] of byte;
	n := 0;

	# First byte: (type << 4) | (size & 0xf), continuation bit
	b := (otype << 4) | (size & 16r0f);
	size >>= 4;
	if(size > 0)
		b |= 16r80;
	buf[n++] = byte b;

	# Continuation bytes
	while(size > 0) {
		b = size & 16r7f;
		size >>= 7;
		if(size > 0)
			b |= 16r80;
		buf[n++] = byte b;
	}

	result := array [n] of byte;
	copybytes(result, 0, buf, 0, n);
	return result;
}

# =====================================================================
# Push Transport: Smart HTTP receive-pack
# =====================================================================

discover_receive(remoteurl: string): (list of Ref, list of string, string)
{
	(refs, caps, err) := advertised(remoteurl, "git-receive-pack");
	if(err != nil)
		err = "discover_receive: " + err;
	return (refs, caps, err);
}

sendpack(remoteurl: string, updates: list of ref RefUpdate,
	 packdata: array of byte, creds: string): string
{
	u := url->makeurl(remoteurl);
	if(u == nil)
		return "bad url";

	host := u.host;
	port := u.port;
	if(port == nil || port == "") {
		if(u.scheme == Url->HTTPS)
			port = "443";
		else
			port = "80";
	}
	addr := "tcp!" + host + "!" + port;

	fd: ref Sys->FD;
	ferr: string;
	if(u.scheme == Url->HTTPS) {
		(fd, ferr) = webclient->tlsdial(addr, host);
		if(ferr != nil)
			return "connect: " + ferr;
	} else {
		c := dial->dial(addr, nil);
		if(c == nil)
			return sprint("dial %s: %r", addr);
		fd = c.dfd;
	}

	path := u.pstart + u.path;
	if(path == nil || path == "")
		path = "/";
	if(len path > 0 && path[len path - 1] == '/')
		path = path[0:len path - 1];
	path += "/git-receive-pack";

	# Build request body: pkt-line ref updates + flush + pack data
	reqparts: list of array of byte;
	reqsize := 0;

	first := 1;
	for(ul := updates; ul != nil; ul = tl ul) {
		upd := hd ul;
		line: string;
		if(first) {
			# First line includes capabilities (null byte separator)
			linedata := upd.oldhash.hex() + " " + upd.newhash.hex() + " " + upd.name;
			# Build with explicit null byte for capabilities
			lb := array of byte linedata;
			capstr := array of byte " report-status\n";
			pktdata := array [len lb + 1 + len capstr] of byte;
			copybytes(pktdata, 0, lb, 0, len lb);
			pktdata[len lb] = byte 0;
			copybytes(pktdata, len lb + 1, capstr, 0, len capstr);
			pkt := mkpktline(pktdata);
			reqparts = pkt :: reqparts;
			reqsize += len pkt;
			first = 0;
		} else {
			line = upd.oldhash.hex() + " " + upd.newhash.hex() + " " + upd.name + "\n";
			pkt := mkpktline(array of byte line);
			reqparts = pkt :: reqparts;
			reqsize += len pkt;
		}
	}

	# Flush after ref updates
	fl := array of byte "0000";
	reqparts = fl :: reqparts;
	reqsize += 4;

	# Pack data
	if(packdata != nil && len packdata > 0) {
		reqparts = packdata :: reqparts;
		reqsize += len packdata;
	}

	# Assemble body (reverse the cons list)
	body := array [reqsize] of byte;
	boff := reqsize;
	for(bl := reqparts; bl != nil; bl = tl bl) {
		chunk := hd bl;
		boff -= len chunk;
		copybytes(body, boff, chunk, 0, len chunk);
	}

	# Build Authorization header
	authhdr := "";
	if(creds != nil && len creds > 0) {
		encoded := base64->enc(array of byte creds);
		authhdr = "Authorization: Basic " + encoded + "\r\n";
	}

	# Send HTTP request
	req := "POST " + path + " HTTP/1.1\r\n";
	req += "Host: " + host + "\r\n";
	req += "Content-Type: application/x-git-receive-pack-request\r\n";
	req += "Content-Length: " + string reqsize + "\r\n";
	req += "User-Agent: Infernode-git/1.0\r\n";
	req += authhdr;
	req += "\r\n";
	reqhdr := array of byte req;

	if(sys->write(fd, reqhdr, len reqhdr) != len reqhdr)
		return "write request header failed";
	if(sys->write(fd, body, len body) != len body)
		return "write request body failed";

	# Read HTTP response headers
	hdrbuf := array [32768] of byte;
	hlen := 0;
	headersdone := 0;
	while(!headersdone && hlen < len hdrbuf) {
		n := sys->read(fd, hdrbuf[hlen:hlen+1], 1);
		if(n <= 0)
			break;
		hlen++;
		if(hlen >= 4 && hdrbuf[hlen-4] == byte '\r' && hdrbuf[hlen-3] == byte '\n'
		   && hdrbuf[hlen-2] == byte '\r' && hdrbuf[hlen-1] == byte '\n')
			headersdone = 1;
	}

	if(!headersdone)
		return "incomplete HTTP response headers";

	hdrstr := string hdrbuf[0:hlen];
	(statusline, nil) := splitline(hdrstr);
	(nil, sfields) := sys->tokenize(statusline, " ");
	if(sfields == nil || tl sfields == nil)
		return "bad HTTP status line";
	code := int hd tl sfields;
	if(code != 200)
		return sprint("HTTP %d", code);

	# Detect chunked transfer encoding
	chunked := 0;
	lhdr := str->tolower(hdrstr);
	if(contains(lhdr, "transfer-encoding: chunked"))
		chunked = 1;

	br := ref BodyReader(fd, chunked, 0, 0, 0);

	# Read response pkt-lines: expect "unpack ok" and "ok <refname>"
	for(;;) {
		(pdata, perr) := bpktread(br);
		if(perr != nil)
			return "response read: " + perr;
		if(pdata == nil)
			break;
		if(len pdata == 0)
			continue;

		# Check for sideband
		band := int pdata[0];
		respline: string;
		if(band == 1 || band == 2 || band == 3) {
			if(band == 3 && len pdata > 1)
				return "remote error: " + printable(string pdata[1:]);
			if(band == 1 && len pdata > 1)
				respline = string pdata[1:];
			else
				continue;
		} else {
			respline = string pdata;
		}

		respline = strtrim(respline);
		if(len respline >= 2 && respline[:2] == "ng")
			return "push rejected: " + printable(respline);
	}

	return nil;
}

legacyweb(r: chan of (Webclient, string))
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil){
		r <-= (nil, sprint("load Legacy: %r"));
		return;
	}
	if((e := legacy->bind()) != nil){
		r <-= (nil, e);
		return;
	}
	wc := load Webclient Webclient->PATH;
	if(wc == nil){
		r <-= (nil, sprint("load Webclient: %r"));
		return;
	}
	if((e = wc->init()) != nil){
		r <-= (nil, "Webclient init: " + e);
		return;
	}
	r <-= (wc, nil);
}
