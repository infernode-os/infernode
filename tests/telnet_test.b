implement TelnetTest;

#
# telnet(1) against a server that sends what it likes: bytes and commands
# at random, cut anywhere, are shown as RFC 854 says, a subnegotiation
# of any length is passed over, the far end's requests are answered, and
# what is typed reaches it whole.
#	-n rounds, -s seed: more of the random ones
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "dial.m";
	dial: Dial;
	Connection: import dial;

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

TelnetTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Cmd: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/telnet_test.b";
WAIT: con 20000;

Se: con 240;
Nop: con 241;
Ayt: con 246;
Here: con "Inferno telnet\r\n";
Ga: con 249;
Sb: con 250;
Will: con 251;
Wont: con 252;
Do: con 253;
Dont: con 254;
Iac: con 255;
Term: con 24;

passed := 0;
failed := 0;
skipped := 0;
rounds := 60;
seed := 1;
port := 0;
listener: ref Connection;

run(name: string, f: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		f(t);
	} exception e {
	"fail:fatal" or "fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# an array that grows
Buf: adt {
	a: array of byte;
	n: int;
	new: fn(): ref Buf;
	put: fn(b: self ref Buf, c: int);
	add: fn(b: self ref Buf, d: array of byte);
	bytes: fn(b: self ref Buf): array of byte;
};

Buf.new(): ref Buf
{
	return ref Buf(array[256] of byte, 0);
}

Buf.put(b: self ref Buf, c: int)
{
	b.add(array[] of {byte c});
}

Buf.add(b: self ref Buf, d: array of byte)
{
	if(b.n + len d > len b.a){
		na := array[2*(b.n + len d)] of byte;
		na[0:] = b.a[0:b.n];
		b.a = na;
	}
	b.a[b.n:] = d;
	b.n += len d;
}

Buf.bytes(b: self ref Buf): array of byte
{
	return b.a[0:b.n];
}

collect(fd: ref Sys->FD, c: chan of array of byte)
{
	b := Buf.new();
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		b.add(buf[0:n]);
	c <-= b.bytes();
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

telnet(in, out: ref Sys->FD, done: chan of int)
{
	null := sys->open("/dev/null", Sys->ORDWR);
	sys->pctl(Sys->NEWFD|Sys->FORKNS, in.fd :: out.fd :: null.fd :: nil);
	sys->dup(in.fd, 0);
	sys->dup(out.fd, 1);
	sys->dup(null.fd, 2);
	in = out = null = nil;
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	{
		m := load Cmd "/dis/telnet.dis";
		m->init(nil, "telnet" :: "127.0.0.1" :: string port :: nil);
	} exception {
	"*" =>
		;
	}
	done <-= 1;
}

serve(send: array of byte, cuts: array of int, c: chan of array of byte)
{
	conn := dial->listen(listener);
	if(conn == nil){
		c <-= nil;
		return;
	}
	fd := sys->open(conn.dir + "/data", Sys->ORDWR);
	got := Buf.new();
	buf := array[8192] of byte;
	# what is typed ends with a mark, and then the server speaks
	while((n := sys->read(fd, buf, len buf)) > 0){
		got.add(buf[0:n]);
		if(got.n >= 4 && string got.a[got.n-4:got.n] == "END\n")
			break;
	}
	o := 0;
	for(i := 0; i < len cuts; i++){
		sys->write(fd, send[o:cuts[i]], cuts[i]-o);
		o = cuts[i];
	}
	sys->write(fd, send[o:], len send - o);
	# all of it has been read once this is answered
	in := got.bytes();
	got = Buf.new();
	sys->write(fd, array[] of {byte Iac, byte Ayt}, 2);
	while((n = sys->read(fd, buf, len buf)) > 0){
		got.add(buf[0:n]);
		if(got.n >= len Here && string got.a[got.n-len Here:got.n] == Here)
			break;
	}
	sys->fprint(conn.cfd, "hangup");
	c <-= in;
}

# what telnet shows of what is sent, and what the server is sent of what
# is typed; nil, nil if it does not end
session(t: ref T, typed, send: array of byte, cuts: array of int): (array of byte, array of byte)
{
	pin := array[2] of ref Sys->FD;
	pout := array[2] of ref Sys->FD;
	if(sys->pipe(pin) < 0 || sys->pipe(pout) < 0)
		t.fatal("pipe");
	oc := chan[1] of array of byte;
	sc := chan[1] of array of byte;
	done := chan[1] of int;
	tc := chan[1] of int;
	spawn serve(send, cuts, sc);
	spawn telnet(pin[1], pout[1], done);
	spawn collect(pout[0], oc);
	pout = nil;
	sys->write(pin[0], typed, len typed);
	spawn timer(WAIT, tc);
	got, shown: array of byte;
	alt {
	got = <-sc =>
		;
	<-tc =>
		t.fatal("what was typed did not reach the server");
	}
	pin[1] = nil;
	alt {
	<-done =>
		;
	<-tc =>
		t.fatal("telnet did not end with its connection");
	}
	alt {
	shown = <-oc =>
		;
	<-tc =>
		t.fatal("telnet's output is still open");
	}
	return (shown, got);
}

same(t: ref T, got, want: array of byte, what: string)
{
	n := len got;
	if(len want < n)
		n = len want;
	for(i := 0; i < n && got[i] == want[i]; i++)
		;
	if(i == len got && i == len want)
		return;
	t.error(sys->sprint("%s: %d bytes, not %d, differing at %d", what, len got, len want, i));
}

typed := array[] of {byte 'E', byte 'N', byte 'D', byte '\n'};

testRandom(t: ref T)
{
	sizes := array[] of {3, 20, 5000};
	for(i := 0; i < rounds; i++){
		rand->init(seed+i);
		send := Buf.new();
		show := Buf.new();
		show.add(typed);	# echoed here, the far end not having said it will
		for(k := rand->rand(40); k >= 0; k--){
			case rand->rand(8) {
			0 =>
				send.put(Iac);
				send.put(Iac);
				show.put(Iac);
			1 =>
				send.put(Iac);
				send.put(Will + rand->rand(4));
				send.put(rand->rand(256));
			2 =>
				send.put(Iac);
				c := Nop + rand->rand(Ga-Nop+1);
				if(c == Ayt)
					c = Ga;
				send.put(c);
			3 =>
				send.put(Iac);
				send.put(Sb);
				for(n := rand->rand(sizes[rand->rand(len sizes)]); n > 0; n--){
					c := rand->rand(256);
					send.put(c);
					if(c == Iac)
						send.put(c);
				}
				send.put(Iac);
				send.put(Se);
			* =>
				for(n := rand->rand(300); n > 0; n--){
					c := rand->rand(Iac);
					send.put(c);
					show.put(c);
				}
			}
		}
		cuts := array[rand->rand(6)] of int;
		o := 0;
		for(j := 0; j < len cuts; j++)
			cuts[j] = o += rand->rand(send.n - o + 1);
		(shown, got) := session(t, typed, send.bytes(), cuts);
		same(t, shown, show.bytes(), sys->sprint("seed %d: shown", seed+i));
		same(t, got, typed, sys->sprint("seed %d: typed", seed+i));
		if(t.failed)
			return;
	}
}

# A subnegotiation was kept as a string, all of it, whatever its length.
testLongSub(t: ref T)
{
	send := array[8*1024*1024] of {* => byte 'x'};
	send[0:] = array[] of {byte 'a', byte Iac, byte Sb, byte Term, byte 0};
	send[len send - 3:] = array[] of {byte Iac, byte Se, byte 'b'};
	t0 := sys->millisec();
	(shown, nil) := session(t, typed, send, nil);
	same(t, shown, array of byte "END\nab", "shown");
	t.log(sys->sprint("%d ms", sys->millisec()-t0));
}

# A byte of 255 typed was a command to the far end, and took the next.
testTypedIac(t: ref T)
{
	in := array[] of {byte 'a', byte Iac, byte 'b', byte Iac, byte Iac, byte 'E', byte 'N', byte 'D', byte '\n'};
	want := array[] of {byte 'a', byte Iac, byte Iac, byte 'b', byte Iac, byte Iac, byte Iac, byte Iac, byte 'E', byte 'N', byte 'D', byte '\n'};
	(nil, got) := session(t, in, nil, nil);
	same(t, got, want, "sent");
}

# Input that ended ended telnet, before the answer.
testInputEnds(t: ref T)
{
	pin := array[2] of ref Sys->FD;
	pout := array[2] of ref Sys->FD;
	sys->pipe(pin);
	sys->pipe(pout);
	sc := chan[1] of array of byte;
	oc := chan[1] of array of byte;
	tc := chan[1] of int;
	done := chan[1] of int;
	spawn serve(array of byte "the answer\n", nil, sc);
	spawn telnet(pin[1], pout[1], done);
	spawn collect(pout[0], oc);
	pout = nil;
	pin[1] = nil;
	sys->write(pin[0], typed, len typed);
	pin[0] = nil;
	spawn timer(WAIT, tc);
	alt {
	shown := <-oc =>
		t.assertseq(string shown, "END\nthe answer\n", "shown");
	<-tc =>
		t.fatal("telnet did not end");
	}
	<-done;
	<-sc;
}

# a port nothing has, and the next with it, below those the host gives to
# connections going out (32768 and up on Linux: one of them had it)
freeport(p: int): int
{
	for(p = 20000 + p % 12000; p < 32700; p++){
		(ok, c) := sys->announce(sys->sprint("tcp!127.0.0.1!%d", p));
		(ok1, c1) := sys->announce(sys->sprint("tcp!127.0.0.1!%d", p+1));
		c.cfd = c1.cfd = nil;
		if(ok >= 0 && ok1 >= 0)
			break;
	}
	return p;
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
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" =>
			if(tl a != nil)
				rounds = int hd (a = tl a);
		"-s" =>
			if(tl a != nil)
				seed = int hd (a = tl a);
		}
	testing->own();
	dial = load Dial Dial->PATH;
	rand = load Rand Rand->PATH;
	if(dial == nil || rand == nil){
		sys->fprint(sys->fildes(2), "cannot load what is needed: %r\n");
		raise "fail:load";
	}
	buf := array[32] of byte;
	n := sys->read(sys->open("/dev/time", Sys->OREAD), buf, len buf);
	port = freeport(int (big string buf[0:n] % big 12000));
	listener = dial->announce(sys->sprint("tcp!127.0.0.1!%d", port));
	if(listener == nil){
		sys->fprint(sys->fildes(2), "cannot announce: %r\n");
		raise "fail:announce";
	}

	run("Random", testRandom);
	run("LongSub", testLongSub);
	run("TypedIac", testTypedIac);
	run("InputEnds", testInputEnds);

	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
