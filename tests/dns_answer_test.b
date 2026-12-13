implement DnsAnswerTest;

#
# ndb/dns -a: DNS questions read from standard input, answered by
# asking a dns file. The test is the other machine (a pipe each way,
# a write a datagram) and the dns file (file2chan), and builds and
# reads the messages itself, from RFC 1035, not with dns's code.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

DnsAnswerTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

DNS: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/dns_answer_test.b";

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

A, MX, TXT, PTR, AAAA, HTTPS, ANY: con iota;
types := array[] of {1, 15, 16, 12, 28, 65, 255};

RD: con 16r0100;
RA: con 16r0080;
QRbit: con 16r8000;

# the dns file: what it is asked, and what it says
asked: list of string;
nasked := 0;
names: list of (string, list of string, string);	# name, lines, error
slow := 0;

setname(name: string, lines: list of string, err: string)
{
	names = (name, lines, err) :: names;
}

lookup(q: string): (list of string, string)
{
	for(l := names; l != nil; l = tl l){
		(n, lines, err) := hd l;
		if(q == n + " ip")
			return (lines, err);
	}
	return (nil, "dns: name does not exist");
}

dnsfile(f: ref Sys->FileIO)
{
	ans: list of (int, list of string);
	for(;;) alt {
	(nil, data, fid, wc) := <-f.write =>
		if(wc == nil){
			nl: list of (int, list of string);
			for(; ans != nil; ans = tl ans)
				if((hd ans).t0 != fid)
					nl = hd ans :: nl;
			ans = nl;
			continue;
		}
		q := string data;
		asked = q :: asked;
		nasked++;
		if(slow)
			sys->sleep(slow);
		(lines, err) := lookup(q);
		if(err != nil){
			wc <-= (0, err);
			continue;
		}
		ans = (fid, lines) :: ans;
		wc <-= (len data, nil);
	(nil, nil, fid, rc) := <-f.read =>
		if(rc == nil)
			continue;
		line: string;
		nl: list of (int, list of string);
		for(; ans != nil; ans = tl ans){
			(id, lines) := hd ans;
			if(id == fid && lines != nil){
				line = hd lines;
				lines = tl lines;
			}
			nl = (id, lines) :: nl;
		}
		ans = nl;
		rc <-= (array of byte line, nil);
	}
}

Srv: adt {
	tofd:	ref Sys->FD;	# questions
	fromfd:	ref Sys->FD;	# answers
	c:	chan of array of byte;
};

ndir := 0;
dir: string;

mkdnsfile(t: ref T)
{
	if(dir != nil)
		return;
	dir = sys->sprint("/tmp/dnsans.%d", sys->pctl(0, nil));
	sys->create(dir, Sys->OREAD, Sys->DMDIR | 8r777);
	if(sys->bind("#s", dir, Sys->MREPL) < 0)
		t.fatal(sys->sprint("bind #s %s: %r", dir));
	f := sys->file2chan(dir, "dns");
	if(f == nil)
		t.fatal(sys->sprint("file2chan %s/dns: %r", dir));
	spawn dnsfile(f);
}

starter(net: string, in, out: ref Sys->FD, pidc: chan of int)
{
	sys->pctl(Sys->NEWFD, in.fd :: out.fd :: 2 :: nil);
	sys->dup(in.fd, 0);
	sys->dup(out.fd, 1);
	in = nil;
	out = nil;
	pidc <-= sys->pctl(0, nil);
	m := load DNS "/dis/ndb/dns.dis";
	if(m == nil){
		sys->fprint(sys->fildes(2), "load /dis/ndb/dns.dis: %r\n");
		return;
	}
	{
		m->init(nil, "dns" :: "-a" :: "-x" :: net :: nil);
	} exception {
	* =>
		;
	}
}

reader(fd: ref Sys->FD, c: chan of array of byte)
{
	for(;;){
		buf := array[4096] of byte;
		n := sys->read(fd, buf, len buf);
		if(n <= 0){
			c <-= nil;
			return;
		}
		c <-= buf[0:n];
	}
}

startat(t: ref T, net: string): ref Srv
{
	mkdnsfile(t);
	q := array[2] of ref Sys->FD;
	a := array[2] of ref Sys->FD;
	if(sys->pipe(q) < 0 || sys->pipe(a) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	pidc := chan of int;
	spawn starter(net, q[0], a[1], pidc);
	<-pidc;
	s := ref Srv(q[1], a[0], chan of array of byte);
	spawn reader(s.fromfd, s.c);
	return s;
}

start(t: ref T): ref Srv
{
	return startat(t, dir0(t));
}

dir0(t: ref T): string
{
	mkdnsfile(t);
	return dir;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# an answer, nil for end of file, or "none" in the string for none in ms
recv(s: ref Srv, ms: int): (array of byte, string)
{
	tc := chan[1] of int;
	spawn timer(tc, ms);
	alt {
	a := <-s.c =>
		if(a == nil)
			return (nil, "eof");
		return (a, nil);
	<-tc =>
		return (nil, "none");
	}
}

put2(a: array of byte, o: int, v: int): int
{
	a[o] = byte (v >> 8);
	a[o+1] = byte v;
	return o + 2;
}

get2(a: array of byte, o: int): int
{
	return (int a[o] << 8) | int a[o+1];
}

# a name as labels
wire(name: string): array of byte
{
	a := array[len name + 2] of byte;
	o := 0;
	(nil, l) := sys->tokenize(name, ".");
	for(; l != nil; l = tl l){
		b := array of byte hd l;
		a[o++] = byte len b;
		a[o:] = b;
		o += len b;
	}
	a[o++] = byte 0;
	return a[0:o];
}

msg(id, flags, nq: int, qs: list of array of byte): array of byte
{
	n := 12;
	for(l := qs; l != nil; l = tl l)
		n += len hd l;
	a := array[n] of byte;
	o := put2(a, 0, id);
	o = put2(a, o, flags);
	o = put2(a, o, nq);
	o = put2(a, o, 0);
	o = put2(a, o, 0);
	o = put2(a, o, 0);
	for(l = qs; l != nil; l = tl l){
		a[o:] = hd l;
		o += len hd l;
	}
	return a;
}

quest(name: array of byte, qtype, class: int): array of byte
{
	a := array[len name + 4] of byte;
	a[0:] = name;
	o := put2(a, len name, qtype);
	put2(a, o, class);
	return a;
}

query(id: int, name: string, qtype: int): array of byte
{
	return msg(id, RD, 1, quest(wire(name), types[qtype], 1) :: nil);
}

Ans: adt {
	id:	int;
	flags:	int;
	rcode:	int;
	nq, nan, nns, nar:	int;
	q:	array of byte;	# the question, as sent back
	addrs:	list of string;
	ttl:	int;
	err:	string;
};

# read an answer strictly: every record an A record for the question's name
parse(a: array of byte, qlen: int): ref Ans
{
	r := ref Ans;
	if(len a < 12){
		r.err = "short";
		return r;
	}
	r.id = get2(a, 0);
	r.flags = get2(a, 2);
	r.rcode = r.flags & 16rF;
	r.nq = get2(a, 4);
	r.nan = get2(a, 6);
	r.nns = get2(a, 8);
	r.nar = get2(a, 10);
	o := 12;
	if(r.nq == 1){
		if(len a < o + qlen){
			r.err = "question cut";
			return r;
		}
		r.q = a[o:o+qlen];
		o += qlen;
	}
	for(i := 0; i < r.nan; i++){
		if(o + 16 > len a){
			r.err = "record cut";
			return r;
		}
		if(get2(a, o) != 16rC00C || get2(a, o+2) != 1 || get2(a, o+4) != 1 || get2(a, o+10) != 4){
			r.err = sys->sprint("record %d is not an A record for the question's name", i);
			return r;
		}
		r.ttl = (get2(a, o+6) << 16) | get2(a, o+8);
		r.addrs = sys->sprint("%d.%d.%d.%d", int a[o+12], int a[o+13], int a[o+14], int a[o+15]) :: r.addrs;
		o += 16;
	}
	if(o != len a)
		r.err = sys->sprint("%d bytes after the answer", len a - o);
	rev: list of string;
	for(; r.addrs != nil; r.addrs = tl r.addrs)
		rev = hd r.addrs :: rev;
	r.addrs = rev;
	return r;
}

ask(t: ref T, s: ref Srv, m: array of byte, what: string): ref Ans
{
	if(sys->write(s.tofd, m, len m) != len m)
		t.fatal(sys->sprint("%s: write: %r", what));
	(a, e) := recv(s, 5000);
	if(e != nil){
		t.error(what + ": no answer: " + e);
		return nil;
	}
	return parse(a, len m - 12);
}

# the answer to one whole question of a name and type
ask1(t: ref T, s: ref Srv, id: int, name: string, qtype: int): ref Ans
{
	m := query(id, name, qtype);
	r := ask(t, s, m, name);
	if(r == nil)
		t.fatal(name + ": nothing to look at");
	t.assert(r.err == nil, name + ": answer: " + r.err);
	t.asserteq(r.id, id, name + ": id");
	t.assert((r.flags & QRbit) != 0, name + ": is a response");
	t.assert((r.flags & RD) != 0, name + ": RD as asked");
	t.asserteq(r.nq, 1, name + ": the question sent back");
	t.asserteq(r.nns, 0, name + ": authority records");
	t.asserteq(r.nar, 0, name + ": additional records");
	if(r.q != nil)
		t.assert(same(r.q, m[12:]), name + ": the question as it was asked");
	return r;
}

same(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

text(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l)
		s += " " + hd l;
	return s;
}

# What comes back for m: everything read before the answer to a question
# sent after it.  dns -a answers one message at a time, in order, so
# whatever m is answered with comes first, however slowly; the question
# after it (MX, answered "not implemented" without asking the dns file)
# has an id m does not.  A wait for m alone took an answer slower than
# the wait (100 ms, 300 ms) for none, and the next question's read got it:
# on the Intel Mac runner, interpreted, Noise's ids were one out from its
# message 190 on.
before(t: ref T, s: ref Srv, m: array of byte, what: string): list of array of byte
{
	pid := 16r7e7e;
	if(len m >= 2 && get2(m, 0) == pid)
		pid++;
	p := query(pid, "next.example.com", MX);
	if(sys->write(s.tofd, m, len m) != len m || sys->write(s.tofd, p, len p) != len p)
		t.fatal(sys->sprint("%s: write: %r", what));
	got: list of array of byte;
	for(;;){
		(a, e) := recv(s, 5000);
		if(e == "eof")
			t.fatal(what + ": it ended");
		if(e != nil){
			t.error(what + ": no answer to the question after it");
			return got;
		}
		if(len a >= 4 && get2(a, 0) == pid && (get2(a, 2) & QRbit) != 0)
			return got;
		got = a :: got;
	}
}

# nothing comes back, and the next question is still answered
silent(t: ref T, s: ref Srv, m: array of byte, what: string)
{
	n0 := nasked;
	got := before(t, s, m, what);
	if(got != nil)
		t.error(sys->sprint("%s: got %d bytes", what, len hd got));
	t.asserteq(nasked, n0, what + ": the dns file was asked");
}

alive(t: ref T, s: ref Srv, what: string)
{
	r := ask(t, s, query(999, "www.example.com", A), what + ": then a good question");
	t.assert(r != nil && r.err == nil && r.rcode == 0 && text(r.addrs) == " 192.0.2.1",
		what + ": then a good question is answered");
}

setup()
{
	names = nil;
	setname("www.example.com", "www.example.com ip\t192.0.2.1" :: nil, nil);
	setname("two.example.com", "two.example.com ip\t192.0.2.2" :: "two.example.com ip\t198.51.100.7" :: nil, nil);
	setname("mixed.example.com", "mixed.example.com ip\t2001:db8::1" :: "mixed.example.com ip\t192.0.2.3" ::
		"mixed.example.com ip\tnot.an.address" :: "junk" :: "mixed.example.com ptr\t192.0.2.9" ::
		"other.example.com ip\t192.0.2.9" :: "mixed.example.com ip\t192.0.2.4 x" ::
		"mixed.example.com ip\t256.0.2.4" :: "mixed.example.com ip\t192.0.2" :: "mixed.example.com ip\t192.0.2.04" ::
		"mixed.example.com ip\t192.0.2.5" :: nil, nil);
	setname("six.example.com", "six.example.com ip\t2001:db8::1" :: nil, nil);
	setname("nodata.example.com", nil, "dns: resource does not exist");
	setname("fail.example.com", nil, "dns: server failed");
	setname("refused.example.com", nil, "gate: refused");
	many: list of string;
	for(i := 60; i >= 1; i--)
		many = sys->sprint("many.example.com ip\t203.0.113.%d", i) :: many;
	setname("many.example.com", many, nil);
	asked = nil;
}

testAddress(t: ref T)
{
	setup();
	s := start(t);
	n0 := nasked;
	r := ask1(t, s, 16r1234, "www.example.com", A);
	t.asserteq(r.rcode, 0, "rcode");
	t.assertseq(text(r.addrs), " 192.0.2.1", "the address");
	t.assert((r.flags & RA) != 0, "RA: it looks names up");
	t.assert((r.flags & 16r7800) == 0, "opcode");
	t.assert((r.flags & 16r0600) == 0, "not authoritative, not truncated");
	t.assert(r.ttl > 0 && r.ttl <= 300, sys->sprint("a short time to live: %d", r.ttl));
	t.asserteq(nasked, n0 + 1, "one question to the dns file");
	if(asked != nil)
		t.assertseq(hd asked, "www.example.com ip", "as a client of dns(8) asks");

	r = ask1(t, s, 2, "two.example.com", A);
	t.assertseq(text(r.addrs), " 192.0.2.2 198.51.100.7", "two addresses, in the file's order");

	r = ask1(t, s, 3, "mixed.example.com", A);
	t.asserteq(r.rcode, 0, "mixed: rcode");
	t.assertseq(text(r.addrs), " 192.0.2.3 192.0.2.5", "only lines that are this name's IPv4 addresses");

	# RD not set is sent back not set
	m := msg(4, 0, 1, quest(wire("www.example.com"), 1, 1) :: nil);
	r = ask(t, s, m, "no RD");
	t.assert(r != nil && r.err == nil && (r.flags & RD) == 0 && text(r.addrs) == " 192.0.2.1", "RD not asked is not set");

	# case is sent back as it came, and asked in lower case
	r = ask1(t, s, 5, "WwW.eXample.COM", A);
	t.assertseq(text(r.addrs), " 192.0.2.1", "a name in mixed case");
	if(asked != nil)
		t.assertseq(hd asked, "www.example.com ip", "asked in lower case");

	# fifty in a row, each its own
	for(i := 0; i < 50; i++){
		name := "www.example.com";
		want := " 192.0.2.1";
		if(i % 2){
			name = "two.example.com";
			want = " 192.0.2.2 198.51.100.7";
		}
		r = ask(t, s, query(1000 + i, name, A), "in a row");
		if(r == nil || r.id != 1000 + i || text(r.addrs) != want){
			t.error(sys->sprint("question %d of fifty in a row", i));
			break;
		}
	}
}

testNoName(t: ref T)
{
	setup();
	s := start(t);
	r := ask1(t, s, 7, "nosuch.example.com", A);
	t.asserteq(r.rcode, 3, "a name that does not exist: NXDOMAIN");
	t.asserteq(r.nan, 0, "and no records");
	r = ask1(t, s, 8, "nodata.example.com", A);
	t.asserteq(r.rcode, 0, "a name with no address: no error");
	t.asserteq(r.nan, 0, "and no records");
	r = ask1(t, s, 9, "six.example.com", A);
	t.asserteq(r.rcode, 0, "a name with only an IPv6 address: no error");
	t.asserteq(r.nan, 0, "and no records");
	r = ask1(t, s, 10, "fail.example.com", A);
	t.asserteq(r.rcode, 2, "a lookup that failed: SERVFAIL");
	r = ask1(t, s, 11, "refused.example.com", A);
	t.asserteq(r.rcode, 2, "any other error: SERVFAIL");
	t.asserteq(r.nan, 0, "and no records");
	alive(t, s, "errors");
}

testOtherTypes(t: ref T)
{
	setup();
	s := start(t);
	n0 := nasked;
	r := ask1(t, s, 20, "www.example.com", AAAA);
	t.asserteq(r.rcode, 0, "AAAA of a name that exists: no error");
	t.asserteq(r.nan, 0, "and no records");
	t.asserteq(nasked, n0 + 1, "the name was looked up");
	r = ask1(t, s, 21, "nosuch.example.com", AAAA);
	t.asserteq(r.rcode, 3, "AAAA of a name that does not exist: NXDOMAIN");

	n0 = nasked;
	other := array[] of {MX, TXT, PTR, HTTPS, ANY};
	for(i := 0; i < len other; i++){
		r = ask1(t, s, 30 + i, "www.example.com", other[i]);
		t.asserteq(r.rcode, 4, sys->sprint("type %d: not implemented", types[other[i]]));
		t.asserteq(r.nan, 0, "and no records");
	}
	# a class that is not the Internet's
	m := msg(40, RD, 1, quest(wire("www.example.com"), 1, 3) :: nil);
	r = ask(t, s, m, "class CH");
	t.assert(r != nil && r.err == nil && r.rcode == 4 && r.nan == 0 && r.id == 40, "class CH: not implemented");
	# opcodes: inverse, status, notify, update
	ops := array[] of {1, 2, 4, 5, 15};
	for(i = 0; i < len ops; i++){
		m = msg(50 + i, RD | ops[i] << 11, 1, quest(wire("www.example.com"), 1, 1) :: nil);
		r = ask(t, s, m, "opcode");
		t.assert(r != nil && r.rcode == 4 && r.nan == 0 && r.id == 50 + i,
			sys->sprint("opcode %d: not implemented", ops[i]));
		if(r != nil)
			t.asserteq((r.flags >> 11) & 16rF, ops[i], "the opcode sent back");
	}
	t.asserteq(nasked, n0, "none of them asked the dns file");
	alive(t, s, "other types");
}

testMalformed(t: ref T)
{
	setup();
	s := start(t);
	n0 := nasked;
	good := query(60, "www.example.com", A);

	# too short to have an id and counts: nothing comes back
	# (a write of no bytes is the end of a pipe, not a message)
	for(i := 1; i < 12; i++)
		silent(t, s, good[0:i], sys->sprint("%d bytes", i));
	# a response is never answered
	silent(t, s, msg(61, QRbit | RD, 1, quest(wire("www.example.com"), 1, 1) :: nil), "a response");
	silent(t, s, msg(62, QRbit | RA | 3, 1, quest(wire("www.example.com"), 1, 1) :: nil), "an error response");

	# cut anywhere after the header: a format error with its id, or nothing
	for(i = 12; i < len good; i++){
		r := ask(t, s, good[0:i], sys->sprint("cut at %d", i));
		if(r == nil)
			continue;
		t.assert(r.id == 60 && r.rcode == 1 && r.nan == 0 && (r.flags & QRbit) != 0,
			sys->sprint("cut at %d: id %d rcode %d records %d", i, r.id, r.rcode, r.nan));
	}

	# no question, two questions
	r := ask(t, s, msg(63, RD, 0, nil), "no question");
	t.assert(r != nil && r.rcode == 1 && r.id == 63, "no question: format error");
	q := quest(wire("www.example.com"), 1, 1);
	r = ask(t, s, msg(64, RD, 2, q :: q :: nil), "two questions");
	t.assert(r != nil && r.rcode == 1 && r.id == 64 && r.nan == 0, "two questions: format error");
	# a count that says more than is there
	r = ask(t, s, msg(65, RD, 7, q :: nil), "seven counted, one there");
	t.assert(r != nil && r.rcode == 1 && r.nan == 0, "a count of seven and one question: format error");

	# names that are not: a pointer to itself, a pointer onward, a
	# pointer to a good name, a reserved length, a label past the end
	bad := array[] of {
		array[] of {byte 16rC0, byte 12},
		array[] of {byte 3, byte 'w', byte 'w', byte 'w', byte 16rC0, byte 12},
		array[] of {byte 16rC0, byte 40},
		array[] of {byte 16r40, byte 'a', byte 0},
		array[] of {byte 16r80, byte 'a', byte 0},
		array[] of {byte 63, byte 'a', byte 0},
	};
	for(i = 0; i < len bad; i++){
		r = ask(t, s, msg(70 + i, RD, 1, quest(bad[i], 1, 1) :: nil), "a bad name");
		t.assert(r != nil && r.id == 70 + i && r.rcode == 1 && r.nan == 0,
			sys->sprint("bad name %d: format error", i));
	}
	# with the bytes they ask for all there: a label of 64 bytes, a
	# pointer with 200 bytes after it, a name of 256 bytes
	lng := array[300] of {* => byte 'a'};
	lng[0] = byte 64;
	lng[65] = byte 0;
	r = ask(t, s, msg(76, RD, 1, quest(lng[0:66], 1, 1) :: nil), "a label of 64 bytes");
	t.assert(r != nil && r.id == 76 && r.rcode == 1 && r.nan == 0, "a label of 64 bytes: format error");
	lng[0] = byte 16rC0;
	lng[1] = byte 12;
	lng[201] = byte 0;
	r = ask(t, s, msg(77, RD, 1, quest(lng[0:202], 1, 1) :: nil), "a pointer with bytes after it");
	t.assert(r != nil && r.id == 77 && r.rcode == 1 && r.nan == 0, "a pointer with 200 bytes after it: format error");
	for(i = 0; i < len lng; i++)
		lng[i] = byte 'a';
	for(i = 0; i < 4; i++)
		lng[i*64] = byte 63;
	lng[256] = byte 0;
	r = ask(t, s, msg(78, RD, 1, quest(lng[0:257], 1, 1) :: nil), "a name of 256 bytes");
	t.assert(r != nil && r.id == 78 && r.rcode == 1 && r.nan == 0, "a name of 256 bytes: format error");
	lng[192] = byte 61;
	lng[254] = byte 0;
	setname(string lng[1:64] + "." + string lng[65:128] + "." + string lng[129:192] + "." + string lng[193:254],
		nil, "dns: resource does not exist");
	r = ask(t, s, msg(79, RD, 1, quest(lng[0:255], 1, 1) :: nil), "a name of 255 bytes");
	t.assert(r != nil && r.id == 79 && r.rcode == 0 && r.nan == 0, "a name of 255 bytes is a name");
	n0++;
	t.asserteq(nasked, n0, "none of it asked the dns file");
	alive(t, s, "malformed messages");
}

# What is in a label goes into a line written to the dns file.
testNameBytes(t: ref T)
{
	setup();
	setname("www.example.com ip\nevil.example.com", "x ip\t192.0.2.66" :: nil, nil);
	setname("evil.example.com", "evil.example.com ip\t192.0.2.66" :: nil, nil);
	s := start(t);
	n0 := nasked;
	labels := array[] of {
		"a b", "a\tb", "a\nb", "a\0b", "a!b", "a/b", "a.b", "a*b", "a\\b", "a\"b", "a'b", "a#b", "é", " ", "a ip",
		"www.example.com ip\nevil",
	};
	for(i := 0; i < len labels; i++){
		b := array of byte labels[i];
		rest := wire("example.com");
		w := array[1 + len b + len rest] of byte;
		w[0] = byte len b;
		w[1:] = b;
		w[1+len b:] = rest;
		r := ask(t, s, msg(80 + i, RD, 1, quest(w, 1, 1) :: nil), "an odd label");
		t.assert(r != nil && r.id == 80 + i && r.rcode != 0 && r.nan == 0,
			sys->sprint("a label %q is no name here", labels[i]));
	}
	# the root, and a name of one label that is a number
	r := ask(t, s, msg(100, RD, 1, quest(array[] of {byte 0}, 1, 1) :: nil), "the root");
	t.assert(r != nil && r.rcode != 0 && r.nan == 0, "the root has no address");
	t.asserteq(nasked, n0, "none of them asked the dns file");
	for(l := asked; l != nil; l = tl l)
		for(j := 0; j < len hd l; j++){
			c := (hd l)[j];
			if(!(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '.' || c == ' ')){
				t.error(sys->sprint("the dns file was asked %q", hd l));
				break;
			}
		}
	# names that are names: digits, a hyphen, an underscore, 63 bytes
	setname("a-1.x_y.example.com", "a-1.x_y.example.com ip\t192.0.2.8" :: nil, nil);
	r = ask1(t, s, 101, "a-1.x_y.example.com", A);
	t.assertseq(text(r.addrs), " 192.0.2.8", "digits, a hyphen and an underscore");
	long := "";
	for(i = 0; i < 63; i++)
		long[len long] = 'a';
	setname(long + ".example.com", long + ".example.com ip\t192.0.2.9" :: nil, nil);
	r = ask1(t, s, 102, long + ".example.com", A);
	t.assertseq(text(r.addrs), " 192.0.2.9", "a label of 63 bytes");
	alive(t, s, "odd names");
}

testSize(t: ref T)
{
	setup();
	s := start(t);
	m := query(110, "many.example.com", A);
	if(sys->write(s.tofd, m, len m) != len m)
		t.fatal(sys->sprint("write: %r"));
	(a, e) := recv(s, 5000);
	if(e != nil)
		t.fatal("no answer: " + e);
	t.assert(len a <= 512, sys->sprint("an answer of %d bytes", len a));
	r := parse(a, len m - 12);
	t.assert(r.err == nil, "whole records: " + r.err);
	t.asserteq(r.rcode, 0, "rcode");
	t.assert(r.nan >= 20 && r.nan < 60, sys->sprint("as many as fit: %d", r.nan));
	if(r.addrs != nil)
		t.assertseq(hd r.addrs, "203.0.113.1", "from the first");

	# an EDNS record after the question changes nothing
	opt := array[] of {byte 0, byte 0, byte 41, byte 16r10, byte 0, byte 0, byte 0, byte 0, byte 0, byte 0, byte 0};
	q := quest(wire("www.example.com"), 1, 1);
	m = msg(111, RD, 1, q :: opt :: nil);
	put2(m, 10, 1);
	if(sys->write(s.tofd, m, len m) != len m)
		t.fatal(sys->sprint("write: %r"));
	(a, e) = recv(s, 5000);
	if(e != nil)
		t.fatal("EDNS: no answer: " + e);
	r = parse(a, len q);
	t.assert(r.err == nil && r.id == 111 && r.rcode == 0 && r.nar == 0 && text(r.addrs) == " 192.0.2.1",
		"a question with an EDNS record: " + r.err);
}

testEnds(t: ref T)
{
	setup();
	# end of input
	s := start(t);
	alive(t, s, "before the end");
	s.tofd = nil;
	(nil, e) := recv(s, 3000);
	t.assertseq(e, "eof", "at the end of its input it ends");

	# no question for a while
	s = start(t);
	alive(t, s, "before the wait");
	(nil, e) = recv(s, 20000);
	t.assertseq(e, "eof", "with no question for a while it ends");

	# a dns file that takes its time is waited for
	s = start(t);
	slow = 1500;
	r := ask(t, s, query(120, "www.example.com", A), "a slow lookup");
	slow = 0;
	t.assert(r != nil && r.rcode == 0 && text(r.addrs) == " 192.0.2.1", "a lookup of 1.5 s is waited for");
}

testNoFile(t: ref T)
{
	setup();
	s := startat(t, "/tmp/dnsans.nosuch");
	r := ask(t, s, query(130, "www.example.com", A), "no dns file");
	t.assert(r != nil && r.id == 130 && r.rcode == 2 && r.nan == 0, "with no dns file: SERVFAIL");
}

# Random bytes and changed questions: an answer or none, and it goes on.
testNoise(t: ref T)
{
	setup();
	s := start(t);
	good := query(140, "two.example.com", A);
	seed := 12345;
	for(i := 0; i < 400; i++){
		m: array of byte;
		seed = seed * 1103515245 + 12345;
		n := (seed >> 16) & 16r3f;
		if(i % 2){
			m = array[len good] of byte;
			m[0:] = good;
			for(j := 0; j <= n % 3; j++){
				seed = seed * 1103515245 + 12345;
				m[((seed >> 16) & 16r7fff) % len m] = byte (seed >> 8);
			}
		}else{
			m = array[n] of byte;
			for(j := 0; j < n; j++){
				seed = seed * 1103515245 + 12345;
				m[j] = byte (seed >> 16);
			}
		}
		if(len m == 0)
			continue;
		got := before(t, s, m, sys->sprint("message %d", i));
		if(got != nil && tl got != nil)
			t.error(sys->sprint("message %d: %d answers", i, len got));
		for(; got != nil; got = tl got){
			a := hd got;
			t.assert(len a >= 12 && len a <= 512 && (get2(a, 2) & QRbit) != 0,
				sys->sprint("message %d: an answer of %d bytes", i, len a));
			if(len m >= 2 && len a >= 2)
				t.asserteq(get2(a, 0), get2(m, 0), sys->sprint("message %d: id", i));
		}
	}
	alive(t, s, "noise");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;

	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}

	testing->init();

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	sys->pctl(Sys->FORKNS, nil);

	run("Address", testAddress);
	run("NoName", testNoName);
	run("OtherTypes", testOtherTypes);
	run("Malformed", testMalformed);
	run("NameBytes", testNameBytes);
	run("Size", testSize);
	run("Ends", testEnds);
	run("NoFile", testNoFile);
	run("Noise", testNoise);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
