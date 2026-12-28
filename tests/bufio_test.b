implement BufioTest;

#
# Tests for the Bufio module (bufio.m)
#
# Covers: sopen, aopen, open, create, getb, getc, gets, gett,
#         putb, putc, puts, ungetb, ungetc, read, write,
#         seek, offset, flush, close; and random mixes of them against a
#         model (-n rounds, -s seed)
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "testing.m";
	testing: Testing;
	T: import testing;

BufioTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/bufio_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# ── sopen: string-backed buffer ──────────────────────────────────────────────

testSopenGetc(t: ref T)
{
	b := bufio->sopen("hello");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	c := b.getc();
	t.asserteq(c, 'h', "sopen getc first char");
	c = b.getc();
	t.asserteq(c, 'e', "sopen getc second char");
	c = b.getc();
	t.asserteq(c, 'l', "sopen getc third char");
	c = b.getc();
	t.asserteq(c, 'l', "sopen getc fourth char");
	c = b.getc();
	t.asserteq(c, 'o', "sopen getc fifth char");
	c = b.getc();
	t.asserteq(c, Bufio->EOF, "sopen getc EOF");
}

testSopenGetb(t: ref T)
{
	b := bufio->sopen("AB");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	v := b.getb();
	t.asserteq(v, int 'A', "getb first byte");
	v = b.getb();
	t.asserteq(v, int 'B', "getb second byte");
	v = b.getb();
	t.asserteq(v, Bufio->EOF, "getb EOF");
}

testSopenGets(t: ref T)
{
	b := bufio->sopen("line1\nline2\nline3");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	s := b.gets('\n');
	t.assertseq(s, "line1\n", "gets first line");
	s = b.gets('\n');
	t.assertseq(s, "line2\n", "gets second line");
	s = b.gets('\n');
	t.assertseq(s, "line3", "gets last line (no newline)");
	s = b.gets('\n');
	t.assertnil(s, "gets at EOF");
}

# Lines of a file longer than bufio's buffer, with runes of one to four
# bytes in them at every place (so some are cut by the buffer's end),
# come back as written; a rune as the terminator ends a line.
testGetsLong(t: ref T)
{
	file := "/tmp/bufio_test.gets." + string sys->pctl(0, nil);
	words := array[] of {"plain", "caf\u00e9", "\u65e5\u672c\u8a9e", "\U0001F680x", "", "0.25 -1 17"};
	lines: list of string;
	text := "";
	n := 0;
	for(i := 0; i < 3000; i++){
		l := "";
		for(j := 0; j <= i % 7; j++)
			l += words[(i + j) % len words] + " ";
		l += string i + "\n";
		lines = l :: lines;
		text += l;
		n++;
	}
	fd := sys->create(file, Sys->OWRITE, 8r644);
	if(fd == nil)
		t.fatal(sys->sprint("cannot create %s: %r", file));
	b := array of byte text;
	t.assert(len b > 3*Sys->ATOMICIO, "the file is several buffers long");
	sys->write(fd, b, len b);
	fd = nil;
	want := array[n] of string;
	for(i = n-1; i >= 0; i--){
		want[i] = hd lines;
		lines = tl lines;
	}
	f := bufio->open(file, Sys->OREAD);
	if(f == nil)
		t.fatal(sys->sprint("cannot open %s: %r", file));
	bad := 0;
	for(i = 0; i < n; i++){
		s := f.gets('\n');
		if(s != want[i] && bad++ < 3)
			t.error(sys->sprint("line %d: got %q, want %q", i, s, want[i]));
	}
	t.asserteq(bad, 0, "every line as written");
	t.assertnil(f.gets('\n'), "then the end");
	f.close();

	# a rune ends a line too
	f = bufio->open(file, Sys->OREAD);
	s := f.gets(16r8a9e);
	t.assertseq(s, "plain 0\ncaf\u00e9 \u65e5\u672c\u8a9e", "a line ended by a rune of three bytes");
	f.close();
	sys->remove(file);
}

testSopenGett(t: ref T)
{
	# gett(sep) takes a SET of terminator characters (not a literal
	# multi-char delimiter) and the returned token INCLUDES the
	# terminator — same convention as gets. See man/2/bufio. The last
	# field has no terminator, so it reads to EOF; a further gett at EOF
	# returns nil.
	b := bufio->sopen("field1:field2:field3");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	s := b.gett(":");
	t.assertseq(s, "field1:", "gett first field includes separator");
	s = b.gett(":");
	t.assertseq(s, "field2:", "gett second field includes separator");
	s = b.gett(":");
	t.assertseq(s, "field3", "gett last field has no separator (EOF)");
	s = b.gett(":");
	t.assertnil(s, "gett at EOF returns nil");
}

testSopenEmpty(t: ref T)
{
	b := bufio->sopen("");
	if(b == nil) {
		t.fatal("sopen returned nil for empty string");
		return;
	}
	c := b.getc();
	t.asserteq(c, Bufio->EOF, "empty sopen getc");
}

# ── aopen: byte-array-backed buffer ──────────────────────────────────────────

testAopen(t: ref T)
{
	data := array of byte "hello world";
	b := bufio->aopen(data);
	if(b == nil) {
		t.fatal("aopen returned nil");
		return;
	}
	s := b.gets('\n');
	t.assertseq(s, "hello world", "aopen gets");
}

# ── ungetc / ungetb ──────────────────────────────────────────────────────────

testUngetc(t: ref T)
{
	b := bufio->sopen("abc");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	c := b.getc();
	t.asserteq(c, 'a', "getc before ungetc");
	b.ungetc();
	c = b.getc();
	t.asserteq(c, 'a', "getc after ungetc");
}

testUngetb(t: ref T)
{
	b := bufio->sopen("xy");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	v := b.getb();
	t.asserteq(v, int 'x', "getb before ungetb");
	b.ungetb();
	v = b.getb();
	t.asserteq(v, int 'x', "getb after ungetb");
}

# ── file I/O: create, write, flush, open, read ──────────────────────────────

TESTFILE: con "/tmp/bufio_test_tmp";

testFileWriteRead(t: ref T)
{
	# Write
	wb := bufio->create(TESTFILE, Bufio->OWRITE, 8r666);
	if(wb == nil) {
		t.skip(sys->sprint("cannot create %s: %r", TESTFILE));
		return;
	}
	wb.puts("hello\n");
	wb.puts("world\n");
	wb.flush();
	wb.close();

	# Read back
	rb := bufio->open(TESTFILE, Bufio->OREAD);
	if(rb == nil) {
		t.fatal(sys->sprint("cannot open %s: %r", TESTFILE));
		return;
	}
	s := rb.gets('\n');
	t.assertseq(s, "hello\n", "file read first line");
	s = rb.gets('\n');
	t.assertseq(s, "world\n", "file read second line");
	s = rb.gets('\n');
	t.assertnil(s, "file read at EOF");
	rb.close();

	# Cleanup
	sys->remove(TESTFILE);
}

testFilePutbGetb(t: ref T)
{
	wb := bufio->create(TESTFILE, Bufio->OWRITE, 8r666);
	if(wb == nil) {
		t.skip(sys->sprint("cannot create %s: %r", TESTFILE));
		return;
	}
	for(i := 0; i < 256; i++)
		wb.putb(byte i);
	wb.flush();
	wb.close();

	rb := bufio->open(TESTFILE, Bufio->OREAD);
	if(rb == nil) {
		t.fatal(sys->sprint("cannot open %s: %r", TESTFILE));
		return;
	}
	for(i = 0; i < 256; i++) {
		v := rb.getb();
		if(!t.asserteq(v, i, sys->sprint("byte %d", i)))
			break;
	}
	v := rb.getb();
	t.asserteq(v, Bufio->EOF, "EOF after 256 bytes");
	rb.close();

	sys->remove(TESTFILE);
}

testFilePutcGetc(t: ref T)
{
	wb := bufio->create(TESTFILE, Bufio->OWRITE, 8r666);
	if(wb == nil) {
		t.skip(sys->sprint("cannot create %s: %r", TESTFILE));
		return;
	}
	wb.putc('H');
	wb.putc('i');
	wb.putc('!');
	wb.flush();
	wb.close();

	rb := bufio->open(TESTFILE, Bufio->OREAD);
	if(rb == nil) {
		t.fatal(sys->sprint("cannot open %s: %r", TESTFILE));
		return;
	}
	t.asserteq(rb.getc(), 'H', "putc/getc H");
	t.asserteq(rb.getc(), 'i', "putc/getc i");
	t.asserteq(rb.getc(), '!', "putc/getc !");
	rb.close();

	sys->remove(TESTFILE);
}

# ── read/write with byte arrays ─────────────────────────────────────────────

testReadWrite(t: ref T)
{
	wb := bufio->create(TESTFILE, Bufio->OWRITE, 8r666);
	if(wb == nil) {
		t.skip(sys->sprint("cannot create %s: %r", TESTFILE));
		return;
	}
	data := array of byte "test data for read/write";
	n := wb.write(data, len data);
	t.asserteq(n, len data, "write length");
	wb.flush();
	wb.close();

	rb := bufio->open(TESTFILE, Bufio->OREAD);
	if(rb == nil) {
		t.fatal(sys->sprint("cannot open %s: %r", TESTFILE));
		return;
	}
	buf := array[100] of byte;
	n = rb.read(buf, len data);
	t.asserteq(n, len data, "read length");
	t.assertseq(string buf[:n], "test data for read/write", "read content");
	rb.close();

	sys->remove(TESTFILE);
}

# ── Unicode handling ─────────────────────────────────────────────────────────

testUnicode(t: ref T)
{
	b := bufio->sopen("Hello");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	c := b.getc();
	t.asserteq(c, 'H', "unicode ascii H");
	s := b.gets('\n');
	t.assertseq(s, "ello", "unicode remainder");
}

# ── offset tracking ─────────────────────────────────────────────────────────

testOffset(t: ref T)
{
	b := bufio->sopen("abcdef");
	if(b == nil) {
		t.fatal("sopen returned nil");
		return;
	}
	off := b.offset();
	t.assert(off == big 0, "initial offset is 0");

	b.getc();  # read 'a'
	b.getc();  # read 'b'
	b.getc();  # read 'c'
	off = b.offset();
	t.assert(off == big 3, "offset after 3 getc");
}

# A string whose last character lay across the end of the buffer lost the
# part after it: the buffer was marked as written out.
testPutsAcross(t: ref T)
{
	file := sys->sprint("/tmp/bufio_across.%d", sys->pctl(0, nil));
	s := "";
	for(i := 0; i < Sys->ATOMICIO - 1; i++)
		s[i] = 'a';
	s += "世";
	b := bufio->create(file, Sys->OWRITE, 8r600);
	if(b == nil)
		t.fatal(sys->sprint("cannot create %s: %r", file));
	t.asserteq(b.puts(s), len s, "characters put");
	b.close();
	b = bufio->open(file, Sys->OREAD);
	r := b.gets(0);
	t.asserteq(len r, len s, "characters read back");
	t.assert(r == s, "the string as it was");
	sys->remove(file);
}

# what aopen is given is the caller's, and can be gone back in
testAopenKept(t: ref T)
{
	a := array[] of {byte 'x', byte 16rE4, byte 16rB8};	# ends within a character
	b := bufio->aopen(a);
	t.assertseq(b.gets('\n'), "x", "what is whole");
	t.asserteq(b.getc(), Bufio->EOF, "then the end");
	t.asserteq(int a[0], 'x', "the array as it was");
	t.assert(b.seek(big 0, 0) == big 0, "back to the start");
	t.asserteq(b.getb(), 'x', "read again");
}

# ── random operations against a model ────────────────────────────────────────

#
# A file is an array of bytes and a place in it; whatever is done through a
# buffer must read, and leave, what doing it to the array would.
#
rounds := 150;
seed0 := 1;
sd: int;

rnd(n: int): int
{
	sd = sd * 1103515245 + 12345;
	return ((sd >> 16) & 16r7fff) % n;
}

# a length: often about the size of the buffer
rlen(): int
{
	case rnd(8) {
	0 =>	return 0;
	1 or 2 or 3 =>	return rnd(12);
	4 =>	return rnd(300);
	5 or 6 =>	return Sys->ATOMICIO - 6 + rnd(12);
	* =>	return rnd(20000);
	}
}

rchar(): int
{
	case rnd(12) {
	0 =>	return '\n';
	1 =>	return 'é';
	2 =>	return '世';
	3 =>	return 16r1F680;
	* =>	return 'a' + rnd(26);
	}
}

rstr(n: int): string
{
	s := "";
	for(i := 0; i < n; i++)
		s[i] = rchar();
	return s;
}

Model: adt {
	a:	array of byte;
	n:	int;		# bytes of a in the file
	pos:	int;

	put:	fn(m: self ref Model, b: array of byte);
	getc:	fn(m: self ref Model): (int, int);
};

Model.put(m: self ref Model, b: array of byte)
{
	if(len b == 0)
		return;
	if(m.pos + len b > len m.a){
		na := array[2 * (m.pos + len b)] of {* => byte 0};
		na[0:] = m.a[0:m.n];
		m.a = na;
	}
	m.a[m.pos:] = b;
	m.pos += len b;
	if(m.pos > m.n)
		m.n = m.pos;
}

Model.getc(m: self ref Model): (int, int)
{
	if(m.pos >= m.n)
		return (Bufio->EOF, 0);
	(c, l, nil) := sys->byte2char(m.a[0:m.n], m.pos);
	if(l == 0)		# the start of a character that is cut off
		return (Bufio->EOF, 0);
	return (c, l);
}

same(a, b: array of byte, n: int): int
{
	for(i := 0; i < n; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# one file, and up to 60 operations on it: what went wrong, or nil
modelround(file: string, seed: int): string
{
	sd = seed;
	m := ref Model(array[0] of byte, 0, 0);
	mode := Sys->ORDWR;
	b: ref Iobuf;
	if(rnd(3) == 0){
		# read alone, what was there
		mode = Sys->OREAD;
		m.put(array of byte rstr(rlen()));
		fd := sys->create(file, Sys->OWRITE, 8r600);
		if(fd == nil || sys->write(fd, m.a, m.n) != m.n)
			return sys->sprint("cannot write %s: %r", file);
		fd = nil;
		m.pos = 0;
		if(rnd(2)){
			b = bufio->aopen(m.a[0:m.n]);
			mode = -1;
		}else
			b = bufio->open(file, Sys->OREAD);
	}else
		b = bufio->create(file, Sys->ORDWR, 8r600);
	if(b == nil)
		return sys->sprint("cannot open %s: %r", file);
	orig := array[m.n] of byte;
	orig[0:] = m.a[0:m.n];
	last := "";
	for(i := 0; i < 60; i++){
		op := rnd(14);
		if(mode != Sys->ORDWR && op >= 7 && op <= 10)
			op -= 7;
		if(mode == -1 && op == 13)	# no file
			op = 6;
		what := "";
		case op {
		0 =>
			n := rlen();
			buf := array[n] of byte;
			want := m.n - m.pos;
			if(want < 0)
				want = 0;
			if(want > n)
				want = n;
			r := b.read(buf, n);
			last += sys->sprint(" read %d", n);
			if(r != want)
				what = sys->sprint("%d bytes, not %d", r, want);
			else if(!same(buf, m.a[m.pos:], r))
				what = "the wrong bytes";
			m.pos += want;
		1 =>
			w := Bufio->EOF;
			if(m.pos < m.n)
				w = int m.a[m.pos++];
			last += " getb";
			if((r := b.getb()) != w)
				what = sys->sprint("%d, not %d", r, w);
			else if(r >= 0 && rnd(2)){
				last += " ungetb";
				if(b.ungetb() != 1)
					what = "refused";
				m.pos--;
			}
		2 or 3 =>
			(w, l) := m.getc();
			m.pos += l;
			last += " getc";
			if((r := b.getc()) != w)
				what = sys->sprint("%d, not %d", r, w);
			else if(r >= 0 && r != Sys->UTFerror && rnd(2)){
				last += " ungetc";
				if(b.ungetc() != 1)
					what = "refused";
				m.pos -= l;
			}
		4 or 5 =>
			sep := "\n";
			if(rnd(3) == 0)
				sep = "é";
			w := "";
			for(;;){
				(c, l) := m.getc();
				if(l == 0)
					break;
				m.pos += l;
				w[len w] = c;
				if(c == sep[0])
					break;
			}
			r: string;
			if(op == 4)
				r = b.gets(sep[0]);
			else
				r = b.gett(sep);
			last += sys->sprint(" get%c", "st"[op-4]);
			if(r != w)
				what = sys->sprint("%d characters, not %d", len r, len w);
		6 =>
			last += " offset";
			if((o := b.offset()) != big m.pos)
				what = sys->sprint("%bd, not %d", o, m.pos);
		7 =>
			a := array of byte rstr(rlen());
			last += sys->sprint(" write %d", len a);
			m.put(a);
			if(b.write(a, len a) != len a)
				what = "short";
		8 =>
			last += " putb";
			c := byte rnd(256);
			m.put(array[] of {c});
			if(b.putb(c) < 0)
				what = "refused";
		9 =>
			c := rchar();
			last += sys->sprint(" putc %x", c);
			m.put(array of byte sys->sprint("%c", c));
			if(b.putc(c) < 0)
				what = "refused";
		10 =>
			s := rstr(rlen());
			last += sys->sprint(" puts %d", len array of byte s);
			m.put(array of byte s);
			if(b.puts(s) != len s)
				what = "short";
		11 or 12 =>
			p := rnd(m.n + 1);
			if(rnd(2) && m.pos <= m.n){
				p = m.pos - 10 + rnd(20);
				if(p < 0 || p > m.n)
					p = 0;
			}
			o := big p;
			how := rnd(3);
			case how {
			1 =>	o -= big m.pos;
			2 =>	o -= big m.n;
			}
			last += sys->sprint(" seek %bd %d", o, how);
			if((r := b.seek(o, how)) != big p)
				what = sys->sprint("%bd, not %d", r, p);
			m.pos = p;
		13 =>
			last += " flush";
			if(b.flush() < 0)
				what = "refused";
			else if((o := int b.offset()) >= m.pos && o <= m.n)
				m.pos = o;	# what was read ahead may be dropped
		}
		if(what == nil && op != 6 && b.offset() != big m.pos)
			what = sys->sprint("then at %bd, not %d", b.offset(), m.pos);
		if(what != nil)
			return last + ": " + what;
	}
	b.close();
	if(mode == -1){
		if(!same(orig, m.a, len orig))
			return last + ": the caller's array was changed";
		return nil;
	}
	fd := sys->open(file, Sys->OREAD);
	buf := array[m.n + 1] of byte;
	if((n := sys->readn(fd, buf, len buf)) != m.n)
		return last + sys->sprint(": the file has %d bytes, not %d", n, m.n);
	if(!same(buf, m.a, n))
		return last + ": the file is not what was written";
	return nil;
}

testModel(t: ref T)
{
	file := sys->sprint("/tmp/bufio_model.%d", sys->pctl(0, nil));
	bad := 0;
	for(i := 0; i < rounds && bad < 5; i++){
		e: string;
		{
			e = modelround(file, seed0 + i);
		} exception x {
		"*" =>
			e = "exception: " + x;
		}
		if(e != nil){
			t.error(sys->sprint("seed %d:%s", seed0 + i, e));
			bad++;
		}
	}
	sys->remove(file);
}

# A write that failed, in the middle of what was put: the flush at the end
# says so, though what was left to write went.  It said all was well, and
# a program that looked there had lost 8K and did not know.
testLost(t: ref T)
{
	sys->bind("#s", "/chan", Sys->MBEFORE);
	name := sys->sprint("bufiolost.%d", sys->pctl(0, nil));
	io := sys->file2chan("/chan", name);
	if(io == nil)
		t.fatal(sys->sprint("file2chan: %r"));
	spawn refusefirst(io);
	b := bufio->open("/chan/" + name, Bufio->OWRITE);
	if(b == nil)
		t.fatal(sys->sprint("open: %r"));
	line := "a line of some length, to be put many times\n";
	for(i := 0; i < 300; i++)
		b.puts(line);
	t.asserteq(b.flush(), Bufio->ERROR, "flush, a write before it refused");
	b.puts(line);
	t.asserteq(b.flush(), 0, "and once it has said so, the next");
	b.close();
}

refusefirst(io: ref Sys->FileIO)
{
	for(n := 0;;) alt {
	(nil, nil, nil, rc) := <-io.read =>
		if(rc != nil)
			rc <-= (nil, "not for reading");
	(nil, data, nil, wc) := <-io.write =>
		if(wc == nil)
			return;
		if(n++ == 0)
			wc <-= (0, "no room");
		else
			wc <-= (len data, nil);
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	testing = load Testing Testing->PATH;

	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(bufio == nil) {
		sys->fprint(sys->fildes(2), "cannot load bufio module: %r\n");
		raise "fail:cannot load bufio";
	}

	testing->init();

	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" or "-s" =>		# rounds of Model, and its first seed
			if(tl a == nil)
				break;
			if(hd a == "-n")
				rounds = int hd tl a;
			else
				seed0 = int hd tl a;
			a = tl a;
		}

	run("SopenGetc", testSopenGetc);
	run("SopenGetb", testSopenGetb);
	run("SopenGets", testSopenGets);
	run("GetsLong", testGetsLong);
	run("SopenGett", testSopenGett);
	run("SopenEmpty", testSopenEmpty);
	run("Aopen", testAopen);
	run("Ungetc", testUngetc);
	run("Ungetb", testUngetb);
	run("FileWriteRead", testFileWriteRead);
	run("FilePutbGetb", testFilePutbGetb);
	run("FilePutcGetc", testFilePutcGetc);
	run("ReadWrite", testReadWrite);
	run("Unicode", testUnicode);
	run("Offset", testOffset);
	run("PutsAcross", testPutsAcross);
	run("AopenKept", testAopenKept);
	run("Model", testModel);
	run("Lost", testLost);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
