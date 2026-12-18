implement Brick;

#
# brick - pair with, configure and mount a styxbrick: a microcontroller
# serving its hardware as a Styx file tree.
#
#	brick key [-d keydir]
#	brick pair [-R] [-d keydir] usbmnt
#	brick wifi usbmnt  <creds
#	brick mount [-abu] [-d keydir] addr mountpoint
#	brick d2 [-u] [-d keydir] [-l leasems] [-r addr] brickmnt dir
#
# Over USB the brick is mounted with plain `mount -A`; physical access
# is the trust boundary.  Over the network it serves Styx inside TLS 1.3
# on TCP, or (-u) over Noise-secured datagrams on UDP (sdg(2)), and both
# ends authenticate by pinned key: `brick pair`, run against the USB
# mount, exchanges the keys.  Nothing about the keys crosses the network
# unverified.
#
# Private keys live in factotum, selected by the public hash of keydir and
# purpose.  keydir (default /usr/$user/keyring/brick) holds only:
#	client.crt	our self-signed X.509 certificate, DER
#	brick.spki	the brick's pin: SHA-256 of its SubjectPublicKeyInfo, hex
#	sdg.brick	the brick's X25519 public key, hex
#	sdg.ctr.a, .b	the datagram handshake counter (sdg(2)'s ctrnext)
#
# -R replaces the complete commander credential set.  The replacement is
# synchronously persisted before any USB configuration is changed.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "keyring.m";
	keyring: Keyring;
include "tls.m";
	tls: TLS;
	Conn: import tls;
include "sdg.m";
	sdg: Sdg;
include "audit.m";
	audit: Audit;
include "factotum.m";
	factotum: Factotum;

include "legacy.m";

Brick: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

PORT: con "564";
udp := 0;
leasems := 500;
reconnaddr: string;	# brick d2 -r: the brick's address, to mount again after a loss
RECONNMS: con 2000;	# transport failing this long: mount again
MINLEASE: con 250;	# grant service issues at most 20/s; renew at lease/5
window := 1;		# brick fetch: reads in flight
nbytes := big 0;	# brick fetch: bytes wanted (0: to end of file)
rotate := 0;		# pair -R: replace the complete persisted candidate

keydir: string;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		fail("load", sys->sprint("can't load %s: %r", Keyring->PATH));

	if(args != nil)
		args = tl args;
	if(args == nil)
		usage();
	cmd := hd args;

	arg := load Arg Arg->PATH;
	if(arg == nil)
		fail("load", sys->sprint("can't load %s: %r", Arg->PATH));
	arg->init(args);
	keydir = "/usr/" + user() + "/keyring/brick";
	flags := Sys->MREPL;
	while((o := arg->opt()) != 0){
		case o {
		'd' =>
			keydir = arg->earg();
		'a' =>
			flags = Sys->MAFTER;
		'b' =>
			flags = Sys->MBEFORE;
		'u' =>
			udp = 1;
		'l' =>
			leasems = int arg->earg();
		'r' =>
			reconnaddr = arg->earg();
		'R' =>
			rotate = 1;
		'w' =>
			window = int arg->earg();
		'n' =>
			nbytes = big arg->earg();
		* =>
			usage();
		}
	}
	args = arg->argv();

	case cmd {
	"key" =>
		if(args != nil)
			usage();
		keylock := pairlock();
		if(rotate)
			delsecret("tls");
		(nil, cert) := loadkeys(1, 1);
		sys->print("%s\n", hex(certpin(cert)));
		keylock = nil;
	"pair" =>
		if(len args != 1)
			usage();
		pair(hd args);
	"wifi" =>
		if(rotate || len args != 1)
			usage();
		wifi(hd args);
	"mount" =>
		if(rotate || len args != 2)
			usage();
		if(udp)
			dmount(hd args, hd tl args, flags);
		else
			mount(hd args, hd tl args, flags);
	"d2" =>
		if(rotate || len args != 2)
			usage();
		d2serve(hd args, hd tl args);
	"fetch" =>
		if(rotate || len args != 1)
			usage();
		fetch(hd args, window, nbytes);
	* =>
		usage();
	}
}

usage()
{
	sys->fprint(sys->fildes(2), "usage:\tbrick key [-R] [-d keydir]\n" +
		"\tbrick pair [-R] [-d keydir] usbmnt\n" +
		"\tbrick wifi usbmnt <creds\n" +
		"\tbrick mount [-abu] [-d keydir] addr mountpoint\n" +
		"\tbrick d2 [-u] [-d keydir] [-l leasems] [-r addr] brickmnt dir\n" +
		"\tbrick fetch [-w window] [-n bytes] file\n");
	raise "fail:usage";
}

fail(status, msg: string)
{
	sys->fprint(sys->fildes(2), "brick: %s\n", msg);
	raise "fail:" + status;
}

#
# Pairing over the USB mount.
#
pair(mnt: string)
{
	lock := pairlock();
	theirs := readfile(mnt + "/config/spki");
	if(len theirs > 0 && theirs[len theirs - 1] == '\n')
		theirs = theirs[0:len theirs - 1];
	if(unhex(theirs) == nil || len theirs != 64)
		fail("pair", "bad pin from brick: " + theirs);

	hassdg := sys->stat(mnt + "/config/sdg").t0 >= 0;
	hasd2 := sys->stat(mnt + "/config/d2").t0 >= 0;
	pub := "";
	if(hassdg){
		(nil, lines) := sys->tokenize(readfile(mnt + "/config/sdg"), "\n");
		for(; lines != nil; lines = tl lines)
			if(hasprefix(hd lines, "pub "))
				pub = (hd lines)[4:];
		if(unhex(pub) == nil || len pub != 64)
			fail("pair", "bad datagram key from brick: " + pub);
	}

	# Construct the complete commander-side candidate before touching USB.
	# -R replaces it as one factotum save; without -R, an interrupted pair
	# reuses the same candidate on retry.
	if(rotate){
		delsecret("tls");
		delsecret("sdg-key");
		delsecret("sdg-psk");
		delsecret("d2");
	}
	(nil, cert) := loadkeys(1, 0);
	mine := hex(certpin(cert));
	key, psk, d2key: array of byte;
	if(hassdg){
		key = loadraw("sdg-key", keydir + "/sdg.key", 1);
		psk = loadraw("sdg-psk", keydir + "/sdg.psk", 1);
	}
	if(hasd2)
		d2key = loadraw("d2", keydir + "/d2.key", 1);
	# This is the commit point.  sync must prove that the candidate reached
	# the configured encrypted keyfile/secstore before the brick is changed.
	syncsecrets(1);

	# Public, reconstructible state may live in the ordinary namespace.
	mkdirs(keydir);
	createbytes(keydir + "/client.crt", cert, 8r644);
	createfile(keydir + "/brick.spki", theirs + "\n", 8r644);
	if(hassdg)
		createfile(keydir + "/sdg.brick", pub + "\n", 8r644);
	if((e := auditlog("pair", "keydir=" + keydir + " pin=" + mine)) != nil)
		fail("pair", e);

	# Every following write is idempotent with the persisted candidate.  A
	# power loss can leave a partial device configuration, but retry completes
	# it without silently replacing any key.
	writefile(mnt + "/config/peer", mine + "\n");
	if(hassdg){
		writefile(mnt + "/config/sdg", "peer " + hex(keyring->x25519_base(key)));
		writefile(mnt + "/config/sdg", "psk " + hex(psk));
	}
	if(hasd2)
		writefile(mnt + "/config/d2", "key " + hex(d2key));

	sys->print("our pin   %s\nbrick pin %s\n", mine, theirs);
	if(hassdg)
		sys->print("datagram  %s\n", pub);
	if(hasd2)
		sys->print("d2 key    set\n");
	d2status := "absent";
	if(hasd2)
		d2status = "set";
	auditlog("paired", "keydir=" + keydir + " brick=" + theirs + " sdg=" + pub +
		" d2key=" + d2status);
	lock = nil;
}

wifi(mnt: string)
{
	buf := array[512] of byte;
	n := 0;
	while(n < len buf && (r := sys->read(sys->fildes(0), buf[n:], len buf - n)) > 0)
		n += r;
	creds := string buf[0:n];
	if(n == 0 || n == len buf || !hasprefix(creds, "ssid "))
		fail("wifi", "expected \"ssid NAME\\npass PASSPHRASE\\n\" on standard input");
	# The record says that credentials were set, and the network's name
	# when the passphrase has a line of its own after it.  It held the
	# first line whatever was on it: "ssid NAME pass PASSPHRASE" on one
	# line put the passphrase in the audit log.
	(nil, ws) := sys->tokenize(creds, "\n");
	what := "mnt=" + mnt + " credentials=set";
	if(ws != nil && tl ws != nil && hasprefix(hd tl ws, "pass "))
		what += " ssid=" + auditvalue((hd ws)[5:]);
	if((e := auditlog("wifi", what)) != nil)
		fail("wifi", e);
	writefile(mnt + "/config/wifi", creds);
}

#
# Mounting over TLS.
#
mount(addr, mntpt: string, flags: int)
{
	if((e := legacyload("tls")) != nil)
		fail("load", e);

	(key, cert) := loadkeys(0, 0);
	syncsecrets(0);
	s := readfile(keydir + "/brick.spki");
	if(len s > 0 && s[len s - 1] == '\n')
		s = s[0:len s - 1];
	pin := unhex(s);
	if(pin == nil || len pin != Keyring->SHA256dlen)
		fail("mount", "bad pin in " + keydir + "/brick.spki; run brick pair");

	if(!hasbang(addr))
		addr = "tcp!" + addr + "!" + PORT;
	(ok, c) := sys->dial(addr, nil);
	if(ok < 0)
		fail("mount", sys->sprint("can't dial %s: %r", addr));

	config := tls->defaultconfig();
	config.suites = TLS->TLS_AES_128_GCM_SHA256 :: TLS->TLS_CHACHA20_POLY1305_SHA256 :: nil;
	config.minver = TLS->TLS13;
	config.maxver = TLS->TLS13;
	config.clientcert = cert;
	config.clientkey = key;
	config.pinspki = pin;
	(conn, err) := tls->client(c.dfd, config);
	if(conn == nil)
		fail("mount", addr + ": " + err);
	c.dfd = nil;

	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		fail("mount", sys->sprint("can't make pipe: %r"));
	pids := chan of int;
	spawn tlsreader(conn, p[1], pids);
	spawn tlswriter(conn, p[1], pids);
	rpid := <-pids;
	wpid := <-pids;
	spawn reaper(conn, rpid, wpid, pids);
	p[1] = nil;

	if(sys->mount(p[0], nil, mntpt, flags, "") < 0){
		err = sys->sprint("mount failed: %r");
		kill(rpid);
		kill(wpid);
		conn.close();
		fail("mount", err);
	}
}

#
# Mounting over datagrams (sdg(2)): every request gets an answer, from
# the brick or, when its deadline passes or the link goes, an error.
#
dmount(addr, mntpt: string, flags: int)
{
	if((e := legacyload("sdg")) != nil)
		fail("load", e);
	k := ref Sdg->Keys;
	k.key = loadraw("sdg-key", keydir + "/sdg.key", 0);
	k.server = unhex(trim(readfile0(keydir + "/sdg.brick")));
	k.psk = loadraw("sdg-psk", keydir + "/sdg.psk", 0);
	syncsecrets(0);
	k.ctrfile = keydir + "/sdg.ctr";
	if(len k.key != 32 || len k.server != 32 || len k.psk != 32)
		fail("mount", "no datagram keys in " + keydir + "; run brick pair");
	if(!hasbang(addr))
		addr = "udp!" + addr + "!" + Sdg->PORT;
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		fail("mount", sys->sprint("can't make pipe: %r"));
	if((e = sdg->relay(addr, k, p[1])) != nil)
		fail("mount", e);
	p[1] = nil;
	if(sys->mount(p[0], nil, mntpt, flags, "") < 0)
		fail("mount", sys->sprint("mount failed: %r"));
}

#
# brick d2: hold safety outputs live for applications (docs/D2-SPEC.md in
# the styxbrick repository).  dir gets ctl, and a file per safety output
# (pwm.2, gpio.5, ...).  Writing a value to an output's file holds the
# output at that value: we renew it with fresh grants every leasems/5 for
# as long as it is wanted; "release" stops, and the brick takes the output
# to failsafe within a lease.  ctl takes "arm" and "safe"; arming is never
# automatic, so after any lapse (a lost link, or this program dying) the
# outputs stay at failsafe until an application arms again.
#
# With -r addr (and -u for datagrams) brick d2 also restores the
# connection: when its commands have failed on the transport (link down,
# timed out, hung up) for RECONNMS, it mounts the brick at brickmnt again
# and opens a new D2 session.  After the brick restarts its old session
# is gone for good, so without this nothing could arm again until brick
# d2 itself was restarted.  It does not arm: ctl reads "failsafe
# (the brick restarted ...)" and "last reconnecting", then "last
# reconnected", until an application writes arm, as after any lapse.
#
Out: adt {
	name:	string;	# pwm/2
	val:	int;
	held:	int;
	io:	ref Sys->FileIO;
	max:	int;	# the brick's lease maximum for it, ms
};

D2: adt {
	devid, boot:	string;
	epoch:	int;
	tau:	int;
	seq:	int;
	key:	array of byte;
	grant, cmd:	ref Sys->FD;
	armed:	int;
	lapsed:	string;	# why we are disarmed, if we were armed
	last:	string;	# the last command's outcome
	bmnt:	string;	# where the brick is mounted
	failsince:	int;	# when commands began failing on the transport (0: they are not)
	lapserec:	int;	# a d2lapse is recorded for this armed period
	gen:	int;	# invalidates commands made from an older state snapshot
};

d2serve(bmnt, dir: string)
{
	if(leasems < MINLEASE)
		fail("d2", sys->sprint("lease must be at least %d ms", MINLEASE));
	key := loadraw("d2", keydir + "/d2.key", 0);
	syncsecrets(0);
	if(key == nil || len key != 32)
		fail("d2", "no D2 key in " + keydir + "; run brick pair");
	d := ref D2;
	d.key = key;
	d.bmnt = bmnt;
	if((e := d2open(d)) != nil)
		fail("d2", e);
	# The safety outputs, from the brick's status.
	outs: list of ref Out;
	(nil, lines) := sys->tokenize(readfile(bmnt + "/d2/status"), "\n");
	for(; lines != nil; lines = tl lines){
		(nil, f) := sys->tokenize(hd lines, " ");
		if(f != nil && (hasprefix(hd f, "pwm/") || hasprefix(hd f, "gpio/"))){
			# "... max N": a lease may be no longer than that (D2's C8)
			m := leasems;
			for(g := f; g != nil && tl g != nil; g = tl g)
				if(hd g == "max"){
					(mv, mok) := num(hd tl g);
					if(!mok)
						fail("d2", sys->sprint("%s reports a lease maximum that is no number: %s", hd f, hd tl g));
					m = mv;
				}
			if(m < MINLEASE)
				fail("d2", sys->sprint("%s reports unsafe lease maximum %d ms", hd f, m));
			outs = ref Out(hd f, 0, 0, nil, m) :: outs;
			if(m < leasems)
				leasems = m;	# one lease for all, so the shortest
		}
	}
	if(outs == nil)
		fail("d2", "the brick has no safety outputs");
	if(sys->bind("#s", dir, Sys->MBEFORE) < 0)
		fail("d2", sys->sprint("can't bind #s on %s: %r", dir));
	ctl := sys->file2chan(dir, "ctl");
	n := len outs;
	o := array[n] of ref Out;
	reads := array[n] of chan of (int, int, int, Sys->Rread);
	writes := array[n] of chan of (int, array of byte, int, Sys->Rwrite);
	for(i := 0; i < n; i++){
		o[i] = hd outs;
		outs = tl outs;
		fname := o[i].name;
		for(j := 0; j < len fname; j++)
			if(fname[j] == '/')
				fname[j] = '.';
		o[i].io = sys->file2chan(dir, fname);
		if(ctl == nil || o[i].io == nil)
			fail("d2", sys->sprint("can't make files in %s: %r", dir));
		reads[i] = o[i].io.read;
		writes[i] = o[i].io.write;
	}
	tick := chan of int;
	spawn d2clock(tick, leasems / 5);
	spawn d2core(d, o, ctl, reads, writes, tick);
}

# Open a D2 session on the brick at d.bmnt: opening clone makes it, its
# text names it; grant and cmd are this session's.
d2open(d: ref D2): string
{
	s := readfile0(d.bmnt + "/d2/clone");
	(nil, w) := sys->tokenize(s, " \n");
	if(len w != 4)
		return "bad answer from " + d.bmnt + "/d2/clone";
	d.devid = hd w;
	d.boot = hd tl w;
	(epoch, eok) := num(hd tl tl w);
	(tau, tok) := num(hd tl tl tl w);
	if(!eok || !tok)
		return "bad answer from " + d.bmnt + "/d2/clone";
	d.epoch = epoch;
	d.tau = tau;
	d.seq = 0;
	# The old session's files, if any, are closed elsewhere: closing a
	# file on a dead mount waits out a request deadline (5 s each, seen
	# when reconnecting).
	if(d.grant != nil || d.cmd != nil){
		spawn dropfds(d.grant, d.cmd);
		d.grant = d.cmd = nil;
	}
	# (opening clone again would make another session: keep this one's)
	d.grant = sys->open(d.bmnt + "/d2/grant", Sys->OREAD);
	d.cmd = sys->open(d.bmnt + "/d2/cmd", Sys->OWRITE);
	if(d.grant == nil || d.cmd == nil)
		return sys->sprint("can't open %s/d2: %r", d.bmnt);
	return nil;
}

dropfds(nil, nil: ref Sys->FD)
{
	# The last references go when this returns.
}

# Mount the brick again and open a new session (brick d2 -r); never arms.
reconnect(d: ref D2, done: chan of int)
{
	e: string;
	# Disarmed from the start: ctl must never read "live" for a session
	# that is being replaced (the brick refuses its commands anyway).
	if(d.armed || d.lapsed == nil)
		d.lapsed = "the brick restarted or the link was lost";
	lapse(d, "reconnect: " + d.lapsed);
	d.armed = 0;
	d.last = "reconnecting";
	{
		sys->unmount(nil, d.bmnt);
		if(udp)
			dmount(reconnaddr, d.bmnt, Sys->MREPL);
		else
			mount(reconnaddr, d.bmnt, Sys->MREPL);
		e = d2open(d);
	} exception x {
	"fail:*" =>
		e = "mount again: " + x[5:];
	}
	if(e == nil){
		d.failsince = 0;
		d.last = "reconnected";
		auditlog("d2reconnect", d2what(d, nil));
	}else{
		d.last = e;
		d.failsince = sys->millisec() - RECONNMS + 1000;	# try again in a second
	}
	done <-= 1;
}

# An error from the transport rather than a refusal by D2.
transport(e: string): int
{
	return contains(e, "link down") || contains(e, "timed out") || contains(e, "hungup") ||
		contains(e, "hung up") || contains(e, "outcome unknown") || contains(e, "i/o") ||
		contains(e, "does not exist") || contains(e, "gone") || contains(e, "rpc error");
}

d2clock(tick: chan of int, ms: int)
{
	for(;;){
		sys->sleep(ms);
		tick <-= 1;
	}
}

d2core(d: ref D2, o: array of ref Out, ctl: ref Sys->FileIO,
	reads: array of chan of (int, int, int, Sys->Rread),
	writes: array of chan of (int, array of byte, int, Sys->Rwrite), tick: chan of int)
{
	renewing := 0;
	renewed := chan of int;
	for(;;) alt {
	(off, nil, nil, rc) := <-ctl.read =>
		if(rc == nil)
			break;
		st := sys->sprint("session %d %s\nlease %d\nlast %s\n",
			d.epoch, armedstr(d), leasems, d.last);
		rc <-= (sliced(st, off), nil);
	(nil, data, nil, wc) := <-ctl.write =>
		if(wc == nil)
			break;
		case trim(string data) {
		"arm" =>
			# Arming gives this program authority over the outputs: not
			# without its record, where this install requires one.
			e := auditlog("d2arm", d2what(d, held(o)));
			if(e != nil)
				d.last = e;
			else{
				g := newgen(d);
				e = d2send(d, "arm", held(o), 1, g);
				# The outcome too: d2arm alone cannot tell a refused arm from one that took.
				if(e == nil)
					auditlog("d2armed", d2what(d, held(o)));
				else
					auditlog("d2armfail", d2what(d, nil) + " why=" + e);
			}
			if(e == nil){
				d.armed = 1;
				d.lapsed = nil;
				d.lapserec = 0;
			}
			wc <-= (len data, e);
		"safe" =>
			g := newgen(d);
			for(i := 0; i < len o; i++)
				o[i].held = 0;
			e := d2send(d, "safe", nil, 0, g);
			d.armed = 0;
			d.lapsed = "safe";
			auditlog("d2safe", d2what(d, nil));	# after: safe never waits on, or fails for, the record
			wc <-= (len data, e);
		* =>
			wc <-= (0, "unknown control message");
		}
	(i, (off, nil, nil, rc)) := <-reads =>
		if(rc == nil)
			break;
		st := "released\n";
		if(o[i].held)
			st = sys->sprint("%d %s\n", o[i].val, armedstr(d));
		rc <-= (sliced(st, off), nil);
	(i, (nil, data, nil, wc)) := <-writes =>
		if(wc == nil)
			break;
		v := trim(string data);
		if(v == "release" || v == "off"){
			# An orderly release: to failsafe now, the others untouched
			# (a lapsed lease would disarm everything).
			g := newgen(d);
			o[i].held = 0;
			e: string;
			if(d.armed)
				e = d2send(d, "release", sys->sprint("%s=0", o[i].name) :: nil, 0, g);
			wc <-= (len data, e);
			break;
		}
		(nv, nok) := num(v);
		if(!nok){
			wc <-= (0, "want a value, or release");
			break;
		}
		oldval := o[i].val;
		oldheld := o[i].held;
		o[i].val = nv;
		o[i].held = 1;
		g := newgen(d);
		# Apply at once (and so learn at once if it is refused).
		e: string;
		if(d.armed)
			e = d2send(d, "set", held(o), 1, g);
		else
			e = "not armed: write arm to ctl";
		if(e != nil){
			o[i].val = oldval;
			o[i].held = oldheld;
		}
		wc <-= (len data, e);
	<-tick =>
		# Renew whatever is held, before its lease runs out - in another
		# process, so that ctl (safe above all) never waits behind a
		# renewal stuck on the link.  One at a time; a ctl or value write
		# advances gen, so the old snapshot cannot pass d2send's final
		# check.  If it was already in write, its lower sequence precedes
		# the newer command at the brick or is refused as old.
		h := held(o);
		if(reconnaddr != nil && d.failsince != 0 && !renewing &&
		   sys->millisec() - d.failsince > RECONNMS){
			renewing = 1;
			spawn reconnect(d, renewed);
		}else if(d.armed && h != nil && !renewing){
			renewing = 1;
			spawn renew(d, h, d.gen, renewed);
		}
	<-renewed =>
		renewing = 0;
	}
}

renew(d: ref D2, h: list of string, gen: int, done: chan of int)
{
	d2send(d, "set", h, 1, gen);
	done <-= 1;
}

newgen(d: ref D2): int
{
	d.gen++;
	return d.gen;
}

held(o: array of ref Out): list of string
{
	l: list of string;
	for(i := 0; i < len o; i++)
		if(o[i].held)
			l = sys->sprint("%s=%d", o[i].name, o[i].val) :: l;
	return l;
}

# One D2 command under a fresh grant; nil, or why it was refused.
d2send(d: ref D2, kind: string, outs: list of string, lease, gen: int): string
{
	if(gen != d.gen)
		return nil;
	gid := 0;
	if(kind != "safe" && kind != "release"){
		buf := array[64] of byte;
		n := 0;
		# The brick issues at most 20 grants a second: wait our turn.
		for(tries := 0; tries < 4; tries++){
			n = sys->pread(d.grant, buf, len buf, big 0);
			if(n > 0)
				break;
			if(!contains(sys->sprint("%r"), "rate"))
				break;
			sys->sleep(55);
		}
		if(gen != d.gen)
			return nil;
		if(n <= 0)
			return d2refused(d, sys->sprint("grant: %r"));
		d.failsince = 0;
		(nil, w) := sys->tokenize(string buf[0:n], " \n");
		if(len w != 3)
			return d2refused(d, "grant: bad answer");
		gok: int;
		(gid, gok) = num(hd tl tl w);
		if(!gok)
			return d2refused(d, "grant: bad answer");
	}
	# the sequence only rises: at its end the session is, not wrapped
	# round to numbers the brick has already seen
	if(d.seq == 16r7fffffff)
		return d2refused(d, "command sequence used up: start brick d2 again");
	d.seq++;
	if(lease)
		lease = leasems;
	body := sys->sprint("d2 %s %s %d %d %s %d %d", d.devid, d.boot, d.epoch, d.seq, kind, gid, lease);
	for(; outs != nil; outs = tl outs)
		body += " " + hd outs;
	b := array of byte body;
	mac := array[Keyring->SHA256dlen] of byte;
	keyring->hmac_sha256(b, len b, d.key, mac, nil);
	m := array of byte (body + " " + hex(mac[0:16]));
	# A release/safe/value write may have overtaken a renewal while its
	# grant read blocked.  Never let that old snapshot reach the device.
	if(gen != d.gen)
		return nil;
	if(sys->write(d.cmd, m, len m) != len m)
		if(gen == d.gen)
			return d2refused(d, sys->sprint("%r"));
	if(gen == d.gen)
		d.last = "ok";
	return nil;
}

# A refusal; a lapsed lease or an evicted session leaves us disarmed.
d2refused(d: ref D2, e: string): string
{
	d.last = e;
	if(transport(e)){
		if(d.failsince == 0)
			d.failsince = sys->millisec();
		# Authority is unprovable from here: the brick will fail safe within a lease.
		d.lapsed = "link: " + e;
		lapse(d, d.lapsed);
		d.armed = 0;
		return e;
	}
	if(contains(e, "not armed") || contains(e, "session") || contains(e, "holding") ||
	   contains(e, "boot")){
		if(d.armed){
			d.lapsed = e;
			lapse(d, e);
		}
		d.armed = 0;
	}
	return e;
}

# One d2lapse per armed period, where authority is first lost or first
# unprovable: a link failure, a reconnect, or the brick's refusal, whichever
# comes first (review 2026-10-30 G4: a lapse under -r went unrecorded).
lapse(d: ref D2, why: string)
{
	if(!d.armed || d.lapserec)
		return;
	d.lapserec = 1;
	auditlog("d2lapse", d2what(d, nil) + " why=" + why);
}

# Which brick and session, and what is held, for an audit record.
d2what(d: ref D2, outs: list of string): string
{
	s := "brick=" + d.devid + " session=" + string d.epoch;
	for(; outs != nil; outs = tl outs)
		s += " " + hd outs;
	return s;
}

# An audit record (auditfs(4)): nil, or why none was made when this
# install requires auditing (Audit->ONFILE).  With auditing off, or no
# /mnt/audit, it is silently nothing.
auditlog(event, msg: string): string
{
	if(audit == nil && (audit = load Audit Audit->PATH) != nil)
		audit->init();
	if(audit != nil && audit->log("brick", event, msg) == 0)
		return nil;
	(ok, nil) := sys->stat(Audit->ONFILE);
	if(ok < 0)
		return nil;
	return "auditing is required here and the record could not be made";
}

# text that is not ours, as one word of an audit record
auditvalue(v: string): string
{
	if(audit == nil && (audit = load Audit Audit->PATH) != nil)
		audit->init();
	if(audit != nil)
		return audit->value(v);
	return string len v + "-characters";
}

armedstr(d: ref D2): string
{
	if(d.armed)
		return "live";
	if(d.lapsed != nil)
		return "failsafe (" + d.lapsed + "; write arm to ctl)";
	return "failsafe (not armed)";
}

sliced(s: string, off: int): array of byte
{
	b := array of byte s;
	if(off >= len b)
		return nil;
	return b[off:];
}

# A number the brick or an application wrote, as the int it is: decimal
# digits, no more than an int holds.  int of a longer string wrapped (a
# lease maximum of 4294967796 read as 500).
num(s: string): (int, int)
{
	if(len s == 0 || len s > 10 || !isnum(s))
		return (0, 0);
	v := big s;
	if(v > big 16r7fffffff)
		return (0, 0);
	return (int v, 1);
}

isnum(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i + len t] == t)
			return 1;
	return 0;
}

# Brick to us: TLS records into the pipe the mount driver reads.
tlsreader(conn: ref Conn, fd: ref Sys->FD, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	buf := array[Sys->ATOMICIO] of byte;
	while((n := conn.read(buf, len buf)) > 0)
		if(sys->write(fd, buf, n) != n)
			break;
	pids <-= 0;
}

# Us to the brick: whatever the mount driver writes, sealed.
tlswriter(conn: ref Conn, fd: ref Sys->FD, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	buf := array[Sys->ATOMICIO] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		if(conn.write(buf, n) != n)
			break;
	pids <-= 0;
}

# When either direction ends (unmount, or the brick went away), stop
# the other and close the connection.
reaper(conn: ref Conn, rpid, wpid: int, done: chan of int)
{
	<-done;
	kill(rpid);
	kill(wpid);
	conn.close();
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

#
# Keys.  Factotum is the persistent and runtime owner; keydir is only a
# public profile.  The slot is a stable, non-secret hash of that profile.
#
secretsdirty := 0;
legacyremove: list of string;

# The lock is removed when its owner closes it or dies, but not when the
# emulator itself is killed: it then stayed, and every later key or pair
# was refused with a message naming only the directory.  One older than
# any operation lasts is taken; a newer one is named, with what to do.
STALELOCK: con 600;	# seconds

pairlock(): ref Sys->FD
{
	mkdirs(keydir);
	lf := keydir + "/pair.lock";
	fd := sys->create(lf, Sys->OWRITE|Sys->OEXCL|Sys->ORCLOSE, 8r600);
	if(fd == nil){
		(ok, d) := sys->stat(lf);
		t := nowsecs();
		if(ok >= 0 && t > 0 && t - d.mtime > STALELOCK){
			# still the file that was looked at, as far as can be told
			(ok2, d2) := sys->stat(lf);
			if(ok2 >= 0 && d2.mtime == d.mtime && d2.qid.path == d.qid.path){
				sys->fprint(sys->fildes(2), "brick: taking %s, left %d s ago\n", lf, t - d.mtime);
				sys->remove(lf);
				fd = sys->create(lf, Sys->OWRITE|Sys->OEXCL|Sys->ORCLOSE, 8r600);
			}
		}
	}
	if(fd == nil)
		fail("keys", "another brick key or pair operation holds " + lf +
			"; if none is running it was left by a crash: remove it");
	return fd;
}

nowsecs(): int
{
	fd := sys->open("/dev/time", Sys->OREAD);
	if(fd == nil)
		return 0;
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 0;
	return int (big string buf[0:n] / big 1000000);
}

ftinit()
{
	if(factotum != nil)
		return;
	factotum = load Factotum Factotum->PATH;
	if(factotum == nil)
		fail("load", sys->sprint("can't load %s: %r", Factotum->PATH));
	factotum->init();
}

slotid(): string
{
	return hex(sha256(array of byte keydir));
}

secretattrs(purpose: string): string
{
	return "proto=pass service=brick role=client slot=" + slotid() +
		" purpose=" + purpose;
}

getsecret(purpose: string): string
{
	ftinit();
	(nil, value) := factotum->getuserpasswd(secretattrs(purpose));
	return value;
}

ftwrite(s: string)
{
	fd := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
	if(fd == nil)
		fail("keys", sys->sprint("cannot open factotum ctl: %r"));
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		fail("keys", sys->sprint("factotum ctl: %r"));
}

addsecret(purpose, value: string)
{
	ftwrite("key " + secretattrs(purpose) + " user=brick !password=" + value);
	secretsdirty = 1;
}

delsecret(purpose: string)
{
	if(getsecret(purpose) == nil)
		return;
	ftwrite("delkey " + secretattrs(purpose));
	secretsdirty = 1;
}

queuelegacy(path: string)
{
	legacyremove = path :: legacyremove;
}

# Synchronize before provisioning even when this invocation added nothing:
# injected keys in an unlocked, backend-less factotum are valid for runtime
# use but are not a durable pairing candidate.
syncsecrets(force: int)
{
	if(!force && !secretsdirty)
		return;
	ftwrite("sync");
	secretsdirty = 0;
	for(; legacyremove != nil; legacyremove = tl legacyremove){
		path := hd legacyremove;
		scrub(path);
		sys->remove(path);
		if(sys->stat(path).t0 >= 0)
			fail("keys", "persisted legacy secret but cannot remove " + path);
	}
}

# Write over a cleartext secret before its name is removed (as far as
# the file system writes in place): removing the name alone left the
# bytes in the freed blocks.
scrub(path: string)
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return;
	(ok, d) := sys->fstat(fd);
	if(ok < 0 || d.length <= big 0 || d.length > big 65536)
		return;
	z := array[int d.length] of {* => byte 0};
	sys->pwrite(fd, z, len z, big 0);
	sys->fwstat(fd, sys->nulldir);	# a wstat changing nothing is a sync
}

# 32 random bytes for a key, read here with the read checked: random(2)'s
# randombuf returns zeros, and no error, when /dev/random cannot be
# opened or read, and a key of zeros would have been paired.
rand32(): array of byte
{
	fd := sys->open("/dev/random", Sys->OREAD);
	if(fd == nil)
		fail("keys", sys->sprint("no random numbers for a key: %r"));
	buf := array[32] of byte;
	for(o := 0; o < len buf;){
		n := sys->read(fd, buf[o:], len buf - o);
		if(n <= 0)
			fail("keys", sys->sprint("no random numbers for a key: %r"));
		o += n;
	}
	return buf;
}

# A legacy cleartext file while credentials are being replaced: not read,
# said, and removed with the others once the new set is saved.
notimported(legacy: string): int
{
	if(!rotate)
		return 0;
	if(sys->stat(legacy).t0 >= 0){
		sys->fprint(sys->fildes(2), "brick: -R: not importing %s; it is removed once the new keys are saved\n", legacy);
		queuelegacy(legacy);
		secretsdirty = 1;
	}
	return 1;
}

# A 32-byte raw secret.  Legacy cleartext files are imported, synchronously
# persisted by the caller, and removed only after that save succeeds.
# Not with -R: it replaces credentials that may have been read, and the
# cleartext files are where they were read from.  -R deleted the
# factotum entries and this then imported the files again, so the brick
# was given the old PSK and D2 key as the new ones.
loadraw(purpose, legacy: string, make: int): array of byte
{
	s := getsecret(purpose);
	if(s != nil){
		key := unhex(s);
		if(key == nil || len key != 32)
			fail("keys", "invalid " + purpose + " key in factotum");
		if(sys->stat(legacy).t0 >= 0){
			queuelegacy(legacy);
			secretsdirty = 1;
		}
		return key;
	}
	if(notimported(legacy))
		s = nil;
	else
		s = trim(readfile0(legacy));
	if(s != nil){
		key := unhex(s);
		if(key == nil || len key != 32)
			fail("keys", "invalid legacy secret " + legacy);
		addsecret(purpose, s);
		queuelegacy(legacy);
		return key;
	}
	if(!make)
		fail("keys", "no " + purpose + " key in factotum; run brick pair");
	key := rand32();
	addsecret(purpose, hex(key));
	return key;
}

# Our TLS private key and certificate are one factotum value.  Keeping the
# reconstructible certificate beside the scalar makes a save interruption
# recoverable without needing a P-256 "derive public" interface.
loadkeys(make, commit: int): (array of byte, array of byte)
{
	bundle := getsecret("tls");
	key, cert: array of byte;
	if(bundle != nil){
		for(i := 0; i < len bundle && bundle[i] != ':'; i++)
			;
		if(i < len bundle){
			key = unhex(bundle[0:i]);
			cert = unhex(bundle[i+1:]);
		}
		if(key == nil || len key != 32 || cert == nil)
			fail("keys", "invalid TLS credential in factotum");
		legacy := keydir + "/client.key";
		if(sys->stat(legacy).t0 >= 0){
			queuelegacy(legacy);
			secretsdirty = 1;
		}
	}else{
		# One-time migration from #1015's draft cleartext scalar
		# (not with -R: see loadraw).
		legacy := keydir + "/client.key";
		if(!notimported(legacy)){
			key = unhex(trim(readfile0(legacy)));
			cert = readbytes(keydir + "/client.crt");
		}
		if(key != nil && len key == 32 && cert != nil){
			addsecret("tls", hex(key) + ":" + hex(cert));
			queuelegacy(legacy);
		}else{
			if(!make)
				fail("keys", "no TLS credential in factotum; run brick pair");

			(ptkey, pt) := keyring->p256_keygen();
			if(ptkey == nil || pt == nil)
				fail("keys", "P-256 key generation failed");
			key = ptkey;
			pub := keyring->p256_point_bytes(pt);
			cert = mkcert(key, pub, "infernode-" + user());
			addsecret("tls", hex(key) + ":" + hex(cert));
		}
	}
	if(commit)
		syncsecrets(1);
	mkdirs(keydir);
	createbytes(keydir + "/client.crt", cert, 8r644);
	return (key, cert);
}

# The pin of a certificate: SHA-256 of its SubjectPublicKeyInfo.
certpin(cert: array of byte): array of byte
{
	spki := findspki(cert);
	if(spki == nil)
		fail("keys", "can't find the key in " + keydir + "/client.crt");
	return sha256(spki);
}

#
# A minimal self-signed X.509 v3 certificate for a P-256 key, signed
# ecdsa-with-SHA256.  Only its key matters (peers pin it), but it is
# well formed so that any X.509 parser accepts it.
#
oid(b: array of int): array of byte
{
	a := array[len b] of byte;
	for(i := 0; i < len b; i++)
		a[i] = byte b[i];
	return der(16r06, a);
}

mkcert(priv, pub: array of byte, cn: string): array of byte
{
	sigalg := der(16r30, oid(array[] of {16r2A, 16r86, 16r48, 16rCE, 16r3D, 16r04, 16r03, 16r02}));
	name := der(16r30, der(16r31, der(16r30, cat(oid(array[] of {16r55, 16r04, 16r03}), der(16r0C, array of byte cn)))));
	validity := der(16r30, cat(der(16r17, array of byte "260101000000Z"),
		der(16r18, array of byte "99991231235959Z")));
	spki := der(16r30, cat(der(16r30, cat(oid(array[] of {16r2A, 16r86, 16r48, 16rCE, 16r3D, 16r02, 16r01}), oid(array[] of {16r2A, 16r86, 16r48, 16rCE, 16r3D, 16r03, 16r01, 16r07}))),
		der(16r03, cat(array[] of {byte 0}, pub))));
	serial := sha256(pub)[0:16];
	serial[0] &= byte 16r7F;
	serial[0] |= byte 16r01;	# positive, minimal: no leading zero byte

	tbs := der(16r30, cat(der(16rA0, der(16r02, array[] of {byte 2})),	# v3
		cat(der(16r02, serial),
		cat(sigalg,
		cat(name,
		cat(validity,
		cat(name, spki)))))));

	raw := keyring->p256_ecdsa_sign(priv, sha256(tbs));
	if(raw == nil || len raw != 64)
		fail("keys", "certificate signature failed");
	sig := der(16r30, cat(derint(raw[0:32]), derint(raw[32:64])));
	return der(16r30, cat(tbs, cat(sigalg, der(16r03, cat(array[] of {byte 0}, sig)))));
}

der(tag: int, body: array of byte): array of byte
{
	n := len body;
	hdr: array of byte;
	if(n < 16r80)
		hdr = array[] of {byte tag, byte n};
	else if(n < 16r100)
		hdr = array[] of {byte tag, byte 16r81, byte n};
	else
		hdr = array[] of {byte tag, byte 16r82, byte (n >> 8), byte n};
	return cat(hdr, body);
}

# DER INTEGER for the unsigned big-endian b.
derint(b: array of byte): array of byte
{
	i := 0;
	while(i < len b - 1 && b[i] == byte 0)
		i++;
	b = b[i:];
	if(int b[0] & 16r80)
		b = cat(array[] of {byte 0}, b);
	return der(16r02, b);
}

# The SubjectPublicKeyInfo in a certificate: the element after the
# subject in tbsCertificate.
findspki(c: array of byte): array of byte
{
	(t, h, n) := tlv(c, 0);
	if(t != 16r30)
		return nil;
	off := h;
	(t, h, n) = tlv(c, off);
	if(t != 16r30)
		return nil;
	off += h;
	end := off + n;
	(t, h, n) = tlv(c, off);
	if(t == 16rA0){
		off += h + n;
		(t, h, n) = tlv(c, off);
	}
	for(i := 0; i < 5; i++){
		if(t < 0 || off + h + n > end)
			return nil;
		off += h + n;
		(t, h, n) = tlv(c, off);
	}
	if(t != 16r30 || off + h + n > end)
		return nil;
	return c[off:off+h+n];
}

tlv(a: array of byte, off: int): (int, int, int)
{
	if(off < 0 || off + 2 > len a)
		return (-1, 0, 0);
	n := int a[off+1];
	h := 2;
	if(n & 16r80){
		k := n & 16r7F;
		if(k == 0 || k > 3 || off + 2 + k > len a)
			return (-1, 0, 0);
		n = 0;
		for(i := 0; i < k; i++)
			n = (n << 8) | int a[off+2+i];
		h += k;
	}
	if(n > len a - off - h)
		return (-1, 0, 0);
	return (int a[off], h, n);
}

#
# Utilities.
#
sha256(a: array of byte): array of byte
{
	d := array[Keyring->SHA256dlen] of byte;
	keyring->sha256(a, len a, d, nil);
	return d;
}

cat(a, b: array of byte): array of byte
{
	r := array[len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

hex(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%.2ux", int a[i]);
	return s;
}

unhex(s: string): array of byte
{
	if(len s == 0 || len s % 2)
		return nil;
	a := array[len s / 2] of byte;
	for(i := 0; i < len a; i++){
		hi := hexval(s[2*i]);
		lo := hexval(s[2*i+1]);
		if(hi < 0 || lo < 0)
			return nil;
		a[i] = byte (hi << 4 | lo);
	}
	return a;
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

trim(s: string): string
{
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == ' '))
		s = s[0:len s - 1];
	return s;
}

hasprefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

hasbang(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == '!')
			return 1;
	return 0;
}

user(): string
{
	return trim(readfile0("/dev/user"));
}

readbytes(f: string): array of byte
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0 || d.length > big 65536)
		return nil;
	buf := array[int d.length] of byte;
	n := 0;
	while(n < len buf && (r := sys->read(fd, buf[n:], len buf - n)) > 0)
		n += r;
	return buf[0:n];
}

# A small file, or "" if it isn't there.
readfile0(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		fail("io", sys->sprint("can't open %s: %r", f));
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		fail("io", sys->sprint("can't read %s: %r", f));
	return string buf[0:n];
}

# One write: the brick takes each write as a whole command.
writefile(f, s: string)
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		fail("io", sys->sprint("can't open %s: %r", f));
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		fail("io", sys->sprint("can't write %s: %r", f));
}

createfile(f, s: string, mode: int)
{
	createbytes(f, array of byte s, mode);
}

createbytes(f: string, b: array of byte, mode: int)
{
	fd := sys->create(f, Sys->OWRITE, mode);
	if(fd == nil)
		fail("io", sys->sprint("can't create %s: %r", f));
	if(sys->write(fd, b, len b) != len b)
		fail("io", sys->sprint("can't write %s: %r", f));
}

mkdirs(d: string)
{
	(ok, nil) := sys->stat(d);
	if(ok >= 0)
		return;
	for(i := len d - 1; i > 0; i--)
		if(d[i] == '/'){
			mkdirs(d[0:i]);
			break;
		}
	fd := sys->create(d, Sys->OREAD, Sys->DMDIR | 8r700);
	if(fd == nil)
		fail("io", sys->sprint("can't make %s: %r", d));
}

#
# Read a file by offset with several reads in flight, writing it to
# stdout in order: over a datagram mount (brick mount -u) one read at a
# time moves one iounit per round trip; a window of them keeps the link
# busy, as TCP keeps data in flight.  For files addressed by offset
# (/adc/data, ordinary files).  Stops at nbytes (if > 0) or end of file.
#
fetch(file: string, w: int, n: big)
{
	fd := sys->open(file, Sys->OREAD);
	if(fd == nil)
		fail("fetch", sys->sprint("can't open %s: %r", file));
	if(w < 1)
		w = 1;
	cnt := sys->iounit(fd);
	if(cnt <= 0)
		cnt = Sys->ATOMICIO;
	jobs := chan of int;
	results := chan of (int, array of byte);
	for(i := 0; i < w; i++)
		spawn fetcher(fd, cnt, jobs, results);
	out := sys->fildes(1);
	held := array[w] of array of byte;	# results ahead of the next to write, by k % w
	next := 0;		# the next chunk to write
	issued := 0;
	written := big 0;
	eof := 0;
	for(; issued < w; issued++)
		jobs <-= issued;
	while(next < issued){
		(k, data) := <-results;
		held[k % w] = data;
		while(next < issued && held[next % w] != nil){
			d := held[next % w];
			held[next % w] = nil;
			if(n > big 0 && written + big len d > n)
				d = d[0:int (n - written)];
			if(len d > 0 && sys->write(out, d, len d) != len d)
				fail("fetch", sys->sprint("write: %r"));
			written += big len d;
			if(len d < cnt)
				eof = 1;		# a short chunk ends the file
			next++;
			if(!eof && (n <= big 0 || big issued * big cnt < n))
				jobs <-= issued++;
		}
	}
	for(i = 0; i < w; i++)
		jobs <-= -1;
}

# One reader: chunk k is bytes [k*cnt, (k+1)*cnt); a short read is
# continued until the chunk is full or the file ends.
fetcher(fd: ref Sys->FD, cnt: int, jobs: chan of int, results: chan of (int, array of byte))
{
	for(;;){
		k := <-jobs;
		if(k < 0)
			return;
		buf := array[cnt] of byte;
		got := 0;
		while(got < cnt){
			m := sys->pread(fd, buf[got:], cnt - got, big k * big cnt + big got);
			if(m <= 0)
				break;
			got += m;
		}
		results <-= (k, buf[0:got]);
	}
}

# brick is an exception to the core (/lib/sh/core): a styxbrick serves
# TLS 1.3 with a P-256 certificate, or sdg (Noise over X25519), which
# its microcontroller can do and CNSA's suite it cannot.  The protocol
# is loaded in a process with the legacy pieces (legacy(2)), and so
# speaks them; the brick is mounted here, in the caller's name space,
# which keeps the core.
legacyload(what: string): string
{
	r := chan of string;
	spawn legacyload0(what, r);
	return <-r;
}

legacyload0(what: string, r: chan of string)
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil) {
		r <-= sys->sprint("can't load %s: %r", Legacy->PATH);
		return;
	}
	if((e := legacy->bind()) != nil) {
		r <-= e;
		return;
	}
	case what {
	"tls" =>
		tls = load TLS TLS->PATH;
		if(tls == nil) {
			r <-= sys->sprint("can't load %s: %r", TLS->PATH);
			return;
		}
		r <-= tls->init();
	"sdg" =>
		sdg = load Sdg Sdg->PATH;
		if(sdg == nil) {
			r <-= sys->sprint("can't load %s: %r", Sdg->PATH);
			return;
		}
		r <-= sdg->init();
	* =>
		r <-= "no such protocol: " + what;
	}
}
