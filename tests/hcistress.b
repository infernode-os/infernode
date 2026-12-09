implement Hcistress;

#
# Stress for the HCI device (#H, hci(3), #1330) on a board with the radio
# free (no /n/dos/bt, so osinit starts no bt9p). Not a _test: the runner
# has no radio. Prints to the console as well, so the serial log shows
# how far a run got if the board stops.
#
#	hcistress churn N	N rounds: open data, a reader, HCI_Reset (and
#				Read_Local_Version), the reader killed in its read,
#				data closed; ctl reset every 5th, a close with an
#				answer on its way every 7th
#	hcistress churnopen N	the same commands and resets on one open
#	hcistress killonly N	one open; each round's reader killed in its read
#	hcistress hangup N	N rounds: an open answering, ctl hangup while its
#				reader waits; the reader ends, a write on the old
#				descriptor fails as hung up, a new open answers,
#				and the old descriptor's close leaves it answering
#	hcistress loss		the host reads at the wrong rate a moment while
#				an inquiry streams events: lost, ctl reset recovers
#	hcistress fuzz SECS	random writes (never a command outside a read-only
#				set), ctl and status at once, a second open
#				refused; the controller answers after
#	hcistress bulk ADDR!CH MB	an RFCOMM echo through bt9p, checked
#	hcistress -e ...	the same through #t's /dev/eia0 (raw H4)
#
include "sys.m";
	sys: Sys;
include "draw.m";

Hcistress: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

D := "/dev/hci0/";
DATA := "/dev/hci0/data";
eia := 0;
Reset: con 16r0c03;
Version: con 16r1001;
Bdaddr: con 16r1009;
Bufsize: con 16r1005;
Features: con 16r1003;
Localname: con 16r0c14;
Bcmbaud: con (16r3f<<10) | 16r18;

lasterr := "";
stderr: ref Sys->FD;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	args = tl args;
	if(args == nil)
		usage();
	if(hd args == "-e"){
		# the old path: #t's eia0, raw H4 bytes
		eia = 1;
		DATA = "/dev/eia0";
		args = tl args;
	}
	cmd := hd args;
	args = tl args;
	case cmd {
	"churn" =>
		if(args == nil) usage();
		churn(int hd args);
	"killonly" =>
		if(args == nil) usage();
		killonly(int hd args);
	"hangup" =>
		if(args == nil) usage();
		hangup(int hd args);
	"churnopen" =>
		if(args == nil) usage();
		churnopen(int hd args);
	"loss" =>
		loss();
	"fuzz" =>
		if(args == nil) usage();
		fuzz(int hd args);
	"bulk" =>
		if(len args < 2) usage();
		bulk(hd args, int hd tl args);
	* =>
		usage();
	}
}

usage()
{
	sys->fprint(stderr, "usage: hcistress churn N | loss | fuzz SECS | bulk ADDR!CH MB\n");
	raise "fail:usage";
}

cons: ref Sys->FD;
say(s: string)
{
	sys->print("%s\n", s);
	if(cons == nil)
		cons = sys->open("#c/cons", Sys->OWRITE);
	if(cons != nil)
		sys->fprint(cons, "hcistress: %s\n", s);
}

nokill := 0;

slurp(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("(%s: %r)", f);
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return s;
}

field(text, key: string): string
{
	(nil, lines) := sys->tokenize(text, "\n");
	for(; lines != nil; lines = tl lines){
		(n, w) := sys->tokenize(hd lines, " \t");
		if(n >= 2 && hd w == key)
			return hd tl w;
	}
	return "?";
}

mainpool(): string
{
	m := slurp("/dev/memory");
	(nil, lines) := sys->tokenize(m, "\n");
	if(lines != nil)
		return hd lines;
	return m;
}

ctl(s: string): string
{
	fd := sys->open(D+"ctl", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open ctl: %r");
	if(sys->fprint(fd, "%s", s) < 0)
		return sys->sprint("%r");
	return nil;
}

Conn: adt {
	fd:	ref Sys->FD;
	c:	chan of array of byte;
	pid:	int;
};

openc(): (ref Conn, string)
{
	fd := sys->open(DATA, Sys->ORDWR);
	if(fd == nil)
		return (nil, sys->sprint("open data: %r"));
	if(eia){
		cfd := sys->open(DATA+"ctl", Sys->OWRITE);
		if(cfd != nil)
			sys->fprint(cfd, "m1");
	}
	c := ref Conn(fd, chan[64] of array of byte, 0);
	pidc := chan of int;
	spawn reader(c, pidc);
	c.pid = <-pidc;
	return (c, nil);
}

closec(c: ref Conn)
{
	if(!nokill)
		kill(c.pid);
	c.fd = nil;
}

kill(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

reader(c: ref Conn, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[65540] of byte;
	for(;;){
		n := sys->read(c.fd, buf, len buf);
		if(n <= 0){
			if(n < 0)
				lasterr = sys->sprint("%r");
			else
				lasterr = "eof";
			c.c <-= nil;
			return;
		}
		p := array[n] of byte;
		p[0:] = buf[0:n];
		c.c <-= p;
	}
}

timer(ms: int, t: chan of int)
{
	sys->sleep(ms);
	t <-= 1;
}

command(op: int, params: array of byte): array of byte
{
	p := array[4 + len params] of byte;
	p[0] = byte 1;
	p[1] = byte op;
	p[2] = byte (op>>8);
	p[3] = byte len params;
	p[4:] = params;
	return p;
}

send(c: ref Conn, op: int, params: array of byte): string
{
	p := command(op, params);
	if(sys->write(c.fd, p, len p) != len p)
		return sys->sprint("write %04ux: %r", op);
	return nil;
}

# the Command Complete (or a failing Command Status) for op
expect(c: ref Conn, op, ms: int): (array of byte, string)
{
	t := chan[1] of int;
	spawn timer(ms, t);
	for(;;) alt {
	p := <-c.c =>
		if(p == nil)
			return (nil, "read: " + lasterr);
		if(len p >= 6 && p[0] == byte 4 && p[1] == byte 16r0e && (int p[4] | int p[5]<<8) == op)
			return (p, nil);
		if(len p >= 7 && p[0] == byte 4 && p[1] == byte 16r0f && (int p[5] | int p[6]<<8) == op && p[3] != byte 0)
			return (p, sys->sprint("status %ux", int p[3]));
	<-t =>
		return (nil, "timeout");
	}
}

call(c: ref Conn, op: int, params: array of byte, ms: int): (array of byte, string)
{
	e := send(c, op, params);
	if(e != nil)
		return (nil, e);
	return expect(c, op, ms);
}

drain(c: ref Conn, ms: int)
{
	t := chan[1] of int;
	spawn timer(ms, t);
	for(;;) alt {
	p := <-c.c =>
		if(p == nil)
			return;
	<-t =>
		return;
	}
}

hcistatus(): string
{
	return slurp(D+"status");
}

summary(s: string): string
{
	return sys->sprint("baud %s lost %s rx %s tx %s badtype %s refused %s framing %s parity %s overrun %s dropped %s held %s resets %s",
		field(s, "baud"), field(s, "lost"), field(s, "rx"), field(s, "tx"), field(s, "badtype"), field(s, "refused"),
		field(s, "framing"), field(s, "parity"), field(s, "overrun"), field(s, "dropped"), field(s, "held"), field(s, "resets"));
}

#
# churn
#
churn(n: int)
{
	m0 := mainpool();
	t0 := sys->millisec();
	fails := 0;
	for(i := 0; i < n; i++){
		if(i % 10 == 0)
			say(sys->sprint("churn round %d", i));
		(c, e) := openc();
		if(c == nil){
			say(sys->sprint("churn %d: %s", i, e));
			fails++;
			sys->sleep(100);
			continue;
		}
		if(!eia && i % 5 == 4 && (e = ctl("reset")) != nil){
			say(sys->sprint("churn %d: ctl reset: %s", i, e));
			fails++;
		}
		if(i % 7 == 6){
			# leave with a command's answer on its way
			send(c, Reset, nil);
			closec(c);
			sys->sleep(300);	# the controller's reset, so the next is not refused busy
			continue;
		}
		(nil, e) = call(c, Reset, nil, 3000);
		if(e == nil && i % 3 == 0)
			(nil, e) = call(c, Version, nil, 2000);
		if(e != nil){
			say(sys->sprint("churn %d: %s; %s", i, e, summary(hcistatus())));
			fails++;
			if(e == "read: " + "HCI framing lost: write reset to ctl")
				ctl("reset");
		}
		closec(c);
	}
	say(sys->sprint("churn: %d rounds, %d failed, %d ms", n, fails, sys->millisec() - t0));
	say("pool before: " + m0);
	say("pool after:  " + mainpool());
	say(summary(hcistatus()));
	if(fails)
		raise "fail:churn";
}

le32(n: int): array of byte
{
	a := array[6] of byte;
	a[0] = byte 0;
	a[1] = byte 0;
	a[2] = byte n;
	a[3] = byte (n>>8);
	a[4] = byte (n>>16);
	a[5] = byte (n>>24);
	return a;
}

#
# loss: the host takes the controller's bytes at the wrong rate for a
# moment, while an inquiry has it sending events, and sends it nothing
# then: framing is lost on the host's side alone, and ctl reset must
# bring the line back with the controller as it was
#
Inquiry: con 16r0401;
InquiryCancel: con 16r0402;

loss()
{
	(c, e) := openc();
	if(c == nil){
		say("loss: " + e);
		raise "fail:loss";
	}
	(nil, e) = call(c, Reset, nil, 3000);
	if(e != nil){
		say("loss: first reset: " + e);
		closec(c);
		raise "fail:loss";
	}
	before := hcistatus();
	# general inquiry, 5 x 1.28 s, unlimited responses: events keep coming
	(nil, e) = call(c, 16r0c05, array[] of {byte 0}, 2000);	# event filter: none
	send(c, Inquiry, array[] of {byte 16r33, byte 16r8b, byte 16r9e, byte 5, byte 0});
	sys->sleep(200);
	if((e = ctl("baud 230400")) != nil)
		say("loss: ctl baud: " + e);
	sys->sleep(300);
	if((e = ctl("baud 115200")) != nil)
		say("loss: ctl baud back: " + e);
	(nil, e) = expect(c, Reset, 2000);	# whatever is read now
	after := hcistatus();
	say("loss: reading after the wrong rate: " + nonil(e, "no error"));
	say("loss: before " + summary(before));
	say("loss: after  " + summary(after));
	lost := field(after, "lost") == "1";
	if((e = ctl("reset")) != nil)
		say("loss: ctl reset: " + e);
	sys->sleep(6500);	# let the inquiry finish: its events are not wanted
	ctl("reset");
	closec(c);
	(c, e) = openc();
	if(c == nil){
		say("loss: reopen: " + e);
		raise "fail:loss";
	}
	(nil, e) = call(c, Reset, nil, 3000);
	if(e == nil)
		(nil, e) = call(c, Version, nil, 2000);
	say("loss: after reset, the controller: " + nonil(e, "answers"));
	say("loss: end " + summary(hcistatus()));
	closec(c);
	if(!lost)
		say("loss: the wrong rate lost no framing (the controller sent nothing then?)");
	if(e != nil)
		raise "fail:loss";
}

nonil(e, ok: string): string
{
	if(e == nil)
		return ok;
	return e;
}

#
# fuzz
#
seed := 1;
rnd(n: int): int
{
	seed = seed * 1103515245 + 12345;
	return ((seed >> 16) & 16r7fff) % n;
}

safeops := array[] of {Version, Bdaddr, Bufsize, Features, Localname};

fuzz(secs: int)
{
	m0 := mainpool();
	(c, e) := openc();
	if(c == nil){
		say("fuzz: " + e);
		raise "fail:fuzz";
	}
	(nil, e) = call(c, Reset, nil, 3000);
	if(e != nil){
		say("fuzz: reset: " + e);
		closec(c);
		raise "fail:fuzz";
	}
	kill(c.pid);	# the fuzzers read for themselves
	done := chan of (string, int, int);
	end := sys->millisec() + secs*1000;
	spawn fzwrite(c.fd, end, 1, done);
	spawn fzwrite(c.fd, end, 2, done);
	spawn fzctl(end, done);
	spawn fzstatus(end, done);
	spawn fzopen(end, done);
	rc := chan of int;
	spawn fzread(c.fd, rc);
	rpid := <-rc;
	for(i := 0; i < 5; i++){
		(who, ok, bad) := <-done;
		say(sys->sprint("fuzz %s: %d ok, %d unexpected", who, ok, bad));
	}
	say("fuzz: reader saw " + summary(hcistatus()));
	# the controller still answers, after a reset of the line
	ctl("reset");
	kill(rpid);
	c.fd = nil;
	sys->sleep(500);
	(c, e) = openc();
	if(c == nil){
		say("fuzz: reopen: " + e);
		raise "fail:fuzz";
	}
	(nil, e) = call(c, Reset, nil, 3000);
	if(e == nil)
		(nil, e) = call(c, Version, nil, 2000);
	say("fuzz: after, the controller: " + nonil(e, "answers"));
	closec(c);
	say("pool before: " + m0);
	say("pool after:  " + mainpool());
	say(summary(hcistatus()));
	if(e != nil)
		raise "fail:fuzz";
}

fzread(fd: ref Sys->FD, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[65540] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0){
			if(n < 0 && sys->sprint("%r") == "HCI framing lost: write reset to ctl"){
				sys->sleep(50);
				continue;
			}
			return;
		}
	}
}

fzwrite(fd: ref Sys->FD, end, s: int, done: chan of (string, int, int))
{
	seed = s;
	ok := 0;
	bad := 0;
	while(sys->millisec() < end){
		case rnd(4) {
		0 =>
			# a safe command, whole
			p := command(safeops[rnd(len safeops)], nil);
			if(sys->write(fd, p, len p) == len p)
				ok++;
			else
				bad++;
		1 =>
			# random bytes: refused unless one packet; never a command
			n := 1 + rnd(300);
			p := array[n] of byte;
			for(i := 0; i < n; i++)
				p[i] = byte rnd(256);
			if(p[0] == byte 1)
				p[0] = byte 4;
			if(sys->write(fd, p, len p) < 0)
				ok++;
			else if(p[0] == byte 2 || p[0] == byte 3 || p[0] == byte 5)
				ok++;	# a packet it took; the controller drops it
			else
				bad++;
		2 =>
			# a command cut short or overlong: refused
			p := command(safeops[rnd(len safeops)], array[rnd(4)] of {* => byte 0});
			n := len p + (rnd(2) * 2 - 1);
			if(n < 1)
				n = 1;
			q := array[n] of {* => byte 0};
			q[0:] = p[0:min(n, len p)];
			if(sys->write(fd, q, len q) < 0)
				ok++;
			else
				bad++;
		3 =>
			# an ACL packet to no connection, up to the controller's size
			l := rnd(1021);
			p := array[5 + l] of {* => byte 16r5a};
			p[0] = byte 2;
			p[1] = byte 16r40;
			p[2] = byte 16r20;
			p[3] = byte l;
			p[4] = byte (l>>8);
			if(sys->write(fd, p, len p) == len p)
				ok++;
			else
				bad++;
		}
		if(rnd(50) == 0)
			sys->sleep(rnd(20));
	}
	done <-= (sys->sprint("writer %d", s), ok, bad);
}

junk := array[] of {
	"", "baud", "baud 0", "baud -1", "baud x", "baud 99999999999", "power", "power on", "power off",
	"reset now", "flow off", "m0", "b9600", "data", "\n\n", "reset reset",
};

fzctl(end: int, done: chan of (string, int, int))
{
	ok := 0;
	bad := 0;
	while(sys->millisec() < end){
		s := junk[rnd(len junk)];
		if(ctl(s) != nil)
			ok++;
		else if(s == "power on" || s == "power off")
			bad++;
		else
			bad++;
		if(rnd(20) == 0){
			if(ctl("reset") == nil)
				ok++;
			else
				bad++;
		}
		sys->sleep(rnd(10));
	}
	done <-= ("ctl", ok, bad);
}

fzstatus(end: int, done: chan of (string, int, int))
{
	ok := 0;
	bad := 0;
	while(sys->millisec() < end){
		s := hcistatus();
		if(field(s, "transport") != "?" && field(s, "resets") != "?")
			ok++;
		else
			bad++;
		# odd offsets and sizes
		fd := sys->open(D+"status", Sys->OREAD);
		if(fd != nil){
			b := array[1 + rnd(40)] of byte;
			sys->seek(fd, big rnd(400), Sys->SEEKSTART);
			sys->read(fd, b, len b);
		}
		ls := slurp(D);
		if(ls == "")
			;
	}
	done <-= ("status", ok, bad);
}

fzopen(end: int, done: chan of (string, int, int))
{
	ok := 0;
	bad := 0;
	while(sys->millisec() < end){
		# data is held: a second open must be refused
		fd := sys->open(D+"data", Sys->ORDWR);
		if(fd == nil)
			ok++;
		else
			bad++;
		fd = nil;
		sys->sleep(5);
	}
	done <-= ("second open", ok, bad);
}

min(a, b: int): int
{
	if(a < b)
		return a;
	return b;
}

#
# bulk: an RFCOMM echo, through bt9p
#
pat(i: int): byte
{
	return byte (i*7 + (i>>8) + (i>>16));
}

bulk(addr: string, mb: int)
{
	h0 := hcistatus();
	t0 := sys->millisec();
	(ok, conn) := sys->dial("bt!" + addr, nil);
	if(ok < 0){
		say(sys->sprint("bulk: dial bt!%s: %r", addr));
		raise "fail:bulk";
	}
	say(sys->sprint("bulk: connected in %d ms", sys->millisec() - t0));
	total := mb * 1024 * 1024;
	wd := chan of int;
	t0 = sys->millisec();
	spawn bulkwrite(conn.dfd, total, wd);
	buf := array[8192] of byte;
	got := 0;
	bad := 0;
	firstbad := -1;
	while(got < total){
		n := sys->read(conn.dfd, buf, len buf);
		if(n <= 0){
			say(sys->sprint("bulk: read at %d: %r", got));
			break;
		}
		for(i := 0; i < n; i++)
			if(buf[i] != pat(got + i)){
				if(firstbad < 0)
					firstbad = got + i;
				bad++;
			}
		got += n;
	}
	ms := sys->millisec() - t0;
	w := <-wd;
	kb := real got / 1024.0;
	say(sys->sprint("bulk: wrote %d, echoed %d, %d wrong (first at %d), %d ms, %.1f KB/s each way",
		w, got, bad, firstbad, ms, kb * 1000.0 / real ms));
	say("bulk: before " + summary(h0));
	say("bulk: after  " + summary(hcistatus()));
	if(got < total || bad)
		raise "fail:bulk";
}

bulkwrite(fd: ref Sys->FD, total: int, wd: chan of int)
{
	buf := array[990] of byte;
	off := 0;
	while(off < total){
		n := len buf;
		if(n > total - off)
			n = total - off;
		for(i := 0; i < n; i++)
			buf[i] = pat(off + i);
		if(sys->write(fd, buf, n) != n){
			sys->print("bulk: write at %d: %r\n", off);
			break;
		}
		off += n;
	}
	wd <-= off;
}

# the same rounds on one open: commands and ctl resets, nothing killed or closed
churnopen(n: int)
{
	m0 := mainpool();
	t0 := sys->millisec();
	fails := 0;
	(c, e) := openc();
	if(c == nil){
		say("churnopen: " + e);
		raise "fail:churn";
	}
	for(i := 0; i < n; i++){
		if(i % 10 == 0)
			say(sys->sprint("churnopen round %d", i));
		if(i % 5 == 4 && (e = ctl("reset")) != nil){
			say(sys->sprint("churnopen %d: ctl reset: %s", i, e));
			fails++;
		}
		(nil, e) = call(c, Reset, nil, 3000);
		if(e == nil && i % 3 == 0)
			(nil, e) = call(c, Version, nil, 2000);
		if(e != nil){
			say(sys->sprint("churnopen %d: %s; %s", i, e, summary(hcistatus())));
			fails++;
			ctl("reset");
		}
	}
	closec(c);
	say(sys->sprint("churnopen: %d rounds, %d failed, %d ms", n, fails, sys->millisec() - t0));
	say("pool before: " + m0);
	say("pool after:  " + mainpool());
	say(summary(hcistatus()));
	if(fails)
		raise "fail:churn";
}

# one open; each round a reader is started, a command answered, and the reader killed in its read
killonly(n: int)
{
	m0 := mainpool();
	fails := 0;
	(c, e) := openc();
	if(c == nil){
		say("killonly: " + e);
		raise "fail:killonly";
	}
	for(i := 0; i < n; i++){
		if(i % 20 == 0)
			say(sys->sprint("killonly round %d", i));
		(nil, e) = call(c, Reset, nil, 3000);
		if(e != nil){
			say(sys->sprint("killonly %d: %s", i, e));
			fails++;
		}
		kill(c.pid);
		sys->sleep(5);
		c.c = chan[64] of array of byte;
		pidc := chan of int;
		spawn reader(c, pidc);
		c.pid = <-pidc;
	}
	closec(c);
	say(sys->sprint("killonly: %d rounds, %d failed", n, fails));
	say("pool before: " + m0);
	say("pool after:  " + mainpool());
	if(fails)
		raise "fail:killonly";
}

hangup(n: int)
{
	m0 := mainpool();
	fails := 0;
	for(i := 0; i < n; i++){
		if(i % 20 == 0)
			say(sys->sprint("hangup round %d", i));
		e := hangup1();
		if(e != nil){
			say(sys->sprint("hangup %d: %s", i, e));
			fails++;
			ctl("hangup");
		}
	}
	say(sys->sprint("hangup: %d rounds, %d failed", n, fails));
	say("pool before: " + m0);
	say("pool after:  " + mainpool());
	say(summary(hcistatus()));
	if(fails)
		raise "fail:hangup";
}

hangup1(): string
{
	(a, e) := openc();
	if(a == nil)
		return e;
	(nil, e) = call(a, Reset, nil, 3000);
	if(e != nil){
		closec(a);
		return "first open: " + e;
	}
	if((e = ctl("hangup")) != nil){
		closec(a);
		return "ctl hangup: " + e;
	}
	# the reader, waiting in its read, ends
	t := chan of int;
	spawn timer(2000, t);
	ended := 0;
	while(!ended){
		alt {
		p := <-a.c =>
			if(p == nil)
				ended = 1;
		<-t =>
			kill(a.pid);
			return "the reader did not end after hangup";
		}
	}
	# the old descriptor's writes fail
	cmd := command(Reset, nil);
	if(sys->write(a.fd, cmd, len cmd) >= 0)
		return "a write on the hung-up descriptor was taken";
	werr := sys->sprint("%r");
	if(!contains(werr, "hung"))
		return "the hung-up write said: " + werr;
	# a new open while the old descriptor is still held
	(b, e2) := openc();
	if(b == nil)
		return "open after hangup: " + e2;
	(nil, e) = call(b, Reset, nil, 3000);
	if(e != nil){
		closec(b);
		return "the new open: " + e;
	}
	# the old one's close does nothing to the new
	a.fd = nil;
	a = nil;
	sys->sleep(20);
	(nil, e) = call(b, Reset, nil, 3000);
	closec(b);
	if(e != nil)
		return "after the old descriptor closed: " + e;
	return nil;
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}
