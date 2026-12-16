implement Sdg;

#
# Styx over datagrams, the client (initiator) side.  The wire format and
# the rules are in the styxbrick repository's docs/STYX-DGRAM.md; the
# brick's side is its src/sdg.c and src/noise.c.
#
# The relay is one core process fed by channels: requests read from the
# mount driver's pipe, decrypted packets from the network, and a clock.
# It owns all session state, so nothing needs locking.
#

include "sys.m";
	sys: Sys;
include "keyring.m";
	keyring: Keyring;
include "security.m";
include "sdg.m";

HASHLEN:	con 32;
NAME:	con "Noise_IKpsk2_25519_ChaChaPoly_SHA256";
PROLOGUE:	con "styxbrick sdg 1";

Pinit, Presp, Pdata, Pcookie: con 1+iota;
# A session's keys last as long as the session: the protocol has no
# rekey, and a mount made again is a new handshake.  A counter is the
# cipher's nonce: a session that has sent, or been sent, this many
# packets under one key is over.
Maxmsgs:	con big 1 << 60;
Maxcookies:	con 3;	# cookies in one connect that restart a try at once
Maxresps:	con 8;	# responses looked at (two X25519s each) in one try
INITLEN:	con 1 + 4 + 108 + 16 + 16;
RESPLEN:	con 1 + 4 + 4 + 32 + 1 + 16;
COOKIELEN:	con 1 + 4 + 8 + 16 + 16;

Tversion:	con 100;
Rerror:	con 107;
Tflush:	con 108;
Twrite:	con 118;
Tmax:	con 126;
Rflushtype:	con 109;

# Where each try's ephemeral key and index come from.  Under emu,
# #c/random is clock jitter, about 80 ms a byte and slower on macOS:
# the 36 bytes a try takes cost 2.5 s on Linux and 11 to 14 s on CI's
# macOS runners, so the tries' 250 ms .. 2 s back-off was never what
# paced them, and one try took the whole of HSDEADLINE.
# #c/notquiterandom is the host's CSPRNG (getrandom, arc4random_buf),
# and on the native kernel the same keyed generator as #c/random (see
# docs/TLS-ENTROPY.md; tls.b reads it for the same reason).
KEYRANDOM:	con Random->NotQuiteRandom;

init(): string
{
	sys = load Sys Sys->PATH;
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return sys->sprint("can't load %s: %r", Keyring->PATH);
	return nil;
}

#
# Noise (initiator only).  The comments name the specification's
# functions; noise.c in the styxbrick repository is the other side.
#
Hs: adt {
	ck:	array of byte;
	h:	array of byte;
	k:	array of byte;
	n:	big;
	s, spub, e, epub, rs, re, psk:	array of byte;

	mixhash:	fn(hs: self ref Hs, d: array of byte);
	mixkey:	fn(hs: self ref Hs, ikm: array of byte);
	mixkeyandhash:	fn(hs: self ref Hs, ikm: array of byte);
	encrypthash:	fn(hs: self ref Hs, p: array of byte): array of byte;
	decrypthash:	fn(hs: self ref Hs, c: array of byte): array of byte;
	dh:	fn(hs: self ref Hs, priv, pub: array of byte): int;
};

sha256(a: array of byte): array of byte
{
	d := array[HASHLEN] of byte;
	keyring->sha256(a, len a, d, nil);
	return d;
}

hmac(key, data: array of byte): array of byte
{
	d := array[HASHLEN] of byte;
	keyring->hmac_sha256(data, len data, key, d, nil);
	return d;
}

hkdf(ck, ikm: array of byte): (array of byte, array of byte, array of byte)
{
	t := hmac(ck, ikm);
	o1 := hmac(t, array[] of {byte 1});
	o2 := hmac(t, cat(o1, array[] of {byte 2}));
	o3 := hmac(t, cat(o2, array[] of {byte 3}));
	return (o1, o2, o3);
}

nonce(n: big): array of byte
{
	b := array[12] of {* => byte 0};
	for(i := 0; i < 8; i++)
		b[4+i] = byte (n >> (8*i));
	return b;
}

seal(k: array of byte, n: big, ad, p: array of byte): array of byte
{
	(c, tag) := keyring->ccpolyencrypt(p, ad, k, nonce(n));
	return cat(c, tag);
}

# nil if forged (p must not be empty: see docs/STYX-DGRAM.md)
unseal(k: array of byte, n: big, ad, c: array of byte): array of byte
{
	if(len c <= 16)
		return nil;
	return keyring->ccpolydecrypt(c[0:len c - 16], ad, c[len c - 16:], k, nonce(n));
}

Hs.mixhash(hs: self ref Hs, d: array of byte)
{
	hs.h = sha256(cat(hs.h, d));
}

Hs.mixkey(hs: self ref Hs, ikm: array of byte)
{
	(ck, tk, nil) := hkdf(hs.ck, ikm);
	hs.ck = ck;
	hs.k = tk;
	hs.n = big 0;
}

Hs.mixkeyandhash(hs: self ref Hs, ikm: array of byte)
{
	(ck, th, tk) := hkdf(hs.ck, ikm);
	hs.ck = ck;
	hs.mixhash(th);
	hs.k = tk;
	hs.n = big 0;
}

Hs.encrypthash(hs: self ref Hs, p: array of byte): array of byte
{
	c := seal(hs.k, hs.n, hs.h, p);
	hs.n++;
	hs.mixhash(c);
	return c;
}

Hs.decrypthash(hs: self ref Hs, c: array of byte): array of byte
{
	p := unseal(hs.k, hs.n, hs.h, c);
	if(p == nil)
		return nil;
	hs.n++;
	hs.mixhash(c);
	return p;
}

# Mix in DH(priv, pub); 0 if it gives no shared secret.  x25519 is nil
# for a low-order pub (the all-zero result, refused as RFC 7748 6.1
# allows) and raises on a key that is not 32 bytes.  Mixing nil in
# instead, as this did, takes the DH out of the key: Noise IK's static
# DH would then authenticate nothing, leaving the PSK alone.
Hs.dh(hs: self ref Hs, priv, pub: array of byte): int
{
	ss: array of byte;
	{
		ss = keyring->x25519(priv, pub);
	} exception {
	* =>
		ss = nil;
	}
	if(ss == nil || len ss != 32)
		return 0;
	hs.mixkey(ss);
	return 1;
}

# Every key a handshake uses is 32 bytes.
keyserr(k: ref Keys): string
{
	if(k == nil)
		return "sdg: no keys";
	if(len k.key != 32)
		return "sdg: our private key is not 32 bytes";
	if(len k.server != 32)
		return "sdg: the server's public key is not 32 bytes";
	if(len k.psk != 32)
		return "sdg: the pre-shared key is not 32 bytes";
	if(k.ctrfile == nil)
		return "sdg: no counter file";
	return nil;
}

# Message 1, or nil if the server's key gives no shared secret with
# ours or with the ephemeral (es, ss): a fault in the keys configured,
# not in anything received.
handshake1(k: ref Keys, payload: array of byte): (ref Hs, array of byte)
{
	hs := ref Hs;
	hs.h = sha256(array of byte NAME);	# the name exceeds HASHLEN
	hs.ck = hs.h;
	hs.mixhash(array of byte PROLOGUE);
	hs.s = k.key;
	hs.spub = keyring->x25519_base(k.key);
	hs.rs = k.server;
	hs.psk = k.psk;
	hs.mixhash(hs.rs);		# pre-message: the responder's static key
	hs.e = randbytes(32);
	if(hs.e == nil)
		return (nil, nil);	# no random numbers: connect has said so
	hs.epub = keyring->x25519_base(hs.e);
	m := hs.epub;
	hs.mixhash(hs.epub);		# e (and, in a psk handshake, MixKey too)
	hs.mixkey(hs.epub);
	if(!hs.dh(hs.e, hs.rs))		# es
		return (nil, nil);
	m = cat(m, hs.encrypthash(hs.spub));	# s
	if(!hs.dh(hs.s, hs.rs))		# ss
		return (nil, nil);
	m = cat(m, hs.encrypthash(payload));
	return (hs, m);
}

# Message 2: returns its payload, or nil if it does not authenticate,
# a responder's ephemeral key giving no shared secret (ee, se) among it.
handshake2(hs: ref Hs, m: array of byte): array of byte
{
	if(len m < 32 + 16 + 1)
		return nil;
	hs.re = m[0:32];
	hs.mixhash(hs.re);
	hs.mixkey(hs.re);
	if(!hs.dh(hs.e, hs.re))		# ee
		return nil;
	if(!hs.dh(hs.s, hs.re))		# se
		return nil;
	hs.mixkeyandhash(hs.psk);	# psk
	return hs.decrypthash(m[32:]);
}

split(hs: ref Hs): (array of byte, array of byte)
{
	(k1, k2, nil) := hkdf(hs.ck, nil);
	return (k1, k2);
}

# A handshake's own secrets, done with: its ephemeral key, chaining key
# and cipher key.  (The static key and PSK are the caller's, and stay.)
wipe(hs: ref Hs)
{
	if(hs == nil)
		return;
	zero(hs.e);
	zero(hs.ck);
	zero(hs.k);
}

zero(a: array of byte)
{
	for(i := 0; i < len a; i++)
		a[i] = byte 0;
}

# n bytes from KEYRANDOM's device, or nil.  random(2)'s randombuf gives
# zeros, with no error, when the device cannot be opened or read: an
# ephemeral key of zeros, the same every time, in a name space without
# the device.
randbytes(n: int): array of byte
{
	f := "/dev/notquiterandom";
	if(KEYRANDOM == Random->ReallyRandom)
		f = "/dev/random";
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[n] of byte;
	for(o := 0; o < n;){
		k := sys->read(fd, buf[o:], n - o);
		if(k <= 0)
			return nil;
		o += k;
	}
	return buf;
}

#
# The session.
#
Sess: adt {
	fd:	ref Sys->FD;	# the UDP connection
	me, them:	int;
	ksend, krecv:	array of byte;
	ctr:	big;
	recvmax:	big;
	window:	big;
	lastsend:	int;

	send:	fn(s: self ref Sess, plain: array of byte);
	fresh:	fn(s: self ref Sess, c: big): int;
};

Sess.send(s: self ref Sess, plain: array of byte)
{
	if(s.ctr >= Maxmsgs)
		return;		# the key has sealed all it may: the requests time out, and the mount is made again
	hdr := array[13] of byte;
	hdr[0] = byte Pdata;
	put4(hdr, 1, s.them);
	for(i := 0; i < 8; i++)
		hdr[5+i] = byte (s.ctr >> (8*i));
	pkt := cat(hdr, seal(s.ksend, s.ctr, hdr, plain));
	s.ctr++;
	sys->write(s.fd, pkt, len pkt);
	s.lastsend = sys->millisec();
}

# The anti-replay window (64): 1 if c is new, recording it.
Sess.fresh(s: self ref Sess, c: big): int
{
	# a counter with its top bit set is negative here, and no sender
	# reaches it: the comparisons below are of signed numbers
	if(c < big 0 || c >= Maxmsgs)
		return 0;
	if(s.recvmax >= big 64 && c + big 64 <= s.recvmax)
		return 0;
	if(c > s.recvmax || (s.recvmax == big 0 && s.window == big 0)){
		shift := c - s.recvmax;
		if(shift >= big 64)
			s.window = big 0;
		else
			s.window <<= int shift;
		s.window |= big 1;
		s.recvmax = c;
		return 1;
	}
	bit := big 1 << int (s.recvmax - c);
	if((s.window & bit) != big 0)
		return 0;
	s.window |= bit;
	return 1;
}

# The initiation counter: the clock in ns, but never less than one more
# than the last value used, committed before it is sent.
counter(f: string): (array of byte, string)
{
	now := big 0;
	if((fd := sys->open("/dev/time", Sys->OREAD)) != nil){
		buf := array[64] of byte;
		n := sys->read(fd, buf, len buf);
		if(n > 0)
			now = big string buf[0:n] * big 1000;	# microseconds to ns
	}
	(v, err) := ctrnext(f, now);
	if(err != nil)
		return (nil, err);
	b := array[12] of byte;
	secs := v / big 1000000000;
	ns := v % big 1000000000;
	for(i := 0; i < 8; i++)
		b[i] = byte (secs >> (8*(7-i)));
	for(i = 0; i < 4; i++)
		b[8+i] = byte (ns >> (8*(3-i)));
	return (b, nil);
}

#
# The counter's store: two slots, f.a and f.b, each one line "value
# check", check the first 16 hex digits of SHA-256("sdg counter " value).
# A new value goes into the slot not holding the last one, is synced and
# read back, and only then is it returned to be sent; so a crash or a
# short write can spoil only the slot being written, whose value was
# never sent, and the other still holds the last.  Allocators, in this
# process or another sharing the directory, take turns through f.lock,
# made exclusively (OEXCL) and remove-on-close, so a dead owner cannot
# leave it behind.  A file f of the old format, a bare value, is
# read as a slot until the first is written.
#
CTRLOCKWAIT:	con 5000;	# ms to wait for the lock
CTRLOCKREFUSE:	con 500;	# ms the directory must refuse it

ctrnext(f: string, now: big): (big, string)
{
	if(f == nil)
		return (big 0, "sdg: no counter file");
	(lock, lerr) := ctrlock(f + ".lock");
	if(lerr != nil)
		return (big 0, lerr);
	(v, err) := ctrnext0(f, now);
	lock = nil;	# ORCLOSE removes only the file this owner opened
	return (v, err);
}

ctrnext0(f: string, now: big): (big, string)
{
	(sa, va) := ctrslot(f + ".a");
	(sb, vb) := ctrslot(f + ".b");
	(sl, vl) := ctrlegacy(f);
	if(sa != Svalid && sb != Svalid && (sa == Scorrupt || sb == Scorrupt || sl == Scorrupt))
		return (big 0, "sdg: counter " + f + " unreadable: no slot holds a value it can trust; the brick refuses a counter not newer than the last, so restore the file, or pair again");
	last := big 0;
	if(sl == Svalid)
		last = vl;
	if(sa == Svalid && va > last)
		last = va;
	if(sb == Svalid && vb > last)
		last = vb;
	v := now;
	if(v <= last)
		v = last + big 1;
	# Write over the older slot, so the newer is kept if this fails.
	target := f + ".a";
	if(sa == Svalid && (sb != Svalid || va > vb))
		target = f + ".b";
	werr := ctrwrite(target, v);
	if(werr != nil)
		return (big 0, werr);
	(st, got) := ctrslot(target);
	if(st != Svalid || got != v)
		return (big 0, "sdg: counter " + target + " did not read back what was written");
	return (v, nil);
}

Sabsent, Svalid, Scorrupt: con iota;

ctrcheck(v: big): string
{
	d := sha256(array of byte sys->sprint("sdg counter %bd", v));
	s := "";
	for(i := 0; i < 8; i++)
		s += sys->sprint("%.2ux", int d[i]);
	return s;
}

# A slot's state and value.
ctrslot(f: string): (int, big)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil){
		(ok, nil) := sys->stat(f);
		if(ok < 0)
			return (Sabsent, big 0);
		return (Scorrupt, big 0);	# there, but not readable
	}
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0 || n == len buf || int buf[n-1] != '\n')
		return (Scorrupt, big 0);
	(nf, fl) := sys->tokenize(string buf[0:n-1], " ");
	if(nf != 2 || !isdecimal(hd fl))
		return (Scorrupt, big 0);
	v := big hd fl;
	if(v <= big 0 || ctrcheck(v) != hd tl fl)
		return (Scorrupt, big 0);
	return (Svalid, v);
}

# The old single-file counter: a bare decimal value and a newline.
ctrlegacy(f: string): (int, big)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil){
		(ok, nil) := sys->stat(f);
		if(ok < 0)
			return (Sabsent, big 0);
		return (Scorrupt, big 0);
	}
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0 || n == len buf)
		return (Scorrupt, big 0);
	t := string buf[0:n];
	if(t[len t - 1] == '\n')
		t = t[0:len t - 1];
	if(!isdecimal(t))
		return (Scorrupt, big 0);
	return (Svalid, big t);
}

isdecimal(s: string): int
{
	if(s == nil || len s > 19)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

ctrwrite(f: string, v: big): string
{
	fd := sys->create(f, Sys->OWRITE, 8r600);
	if(fd == nil)
		return sys->sprint("sdg: can't write counter %s: %r", f);
	b := array of byte sys->sprint("%bd %s\n", v, ctrcheck(v));
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("sdg: short write to counter %s: %r", f);
	# A wstat changing nothing is a sync (fsync on the host).
	if(sys->fwstat(fd, sys->nulldir) < 0)
		return sys->sprint("sdg: can't sync counter %s: %r", f);
	return nil;
}

ctrlock(lf: string): (ref Sys->FD, string)
{
	t0 := sys->millisec();
	gone := -1;	# when the lock was first found not made and not there
	for(;;){
		fd := sys->create(lf, Sys->OWRITE|Sys->OEXCL|Sys->ORCLOSE, 8r600);
		if(fd != nil)
			return (fd, nil);
		err := sys->sprint("%r");
		(ok, nil) := sys->stat(lf);
		if(ok < 0){
			# Not made, and not there to be waited for: the directory
			# refuses it, or a holder let go between the create and the
			# stat (with several allocators that happens many times in
			# a row; on Windows a file removed on close stays, delete
			# pending, while another handle is open).  Refused only
			# when it lasts CTRLOCKREFUSE, or the directory is not there.
			(dok, nil) := sys->stat(dirname(lf));
			if(dok < 0)
				return (nil, sys->sprint("sdg: can't make counter lock %s: %s", lf, err));
			now := sys->millisec();
			if(gone < 0)
				gone = now;
			else if(now - gone >= CTRLOCKREFUSE)
				return (nil, sys->sprint("sdg: can't make counter lock %s: %s", lf, err));
		}else
			gone = -1;
		if(sys->millisec() - t0 > CTRLOCKWAIT)
			return (nil, sys->sprint("sdg: counter lock %s held for %d ms", lf, CTRLOCKWAIT));
		sys->sleep(10);
	}
}

dirname(f: string): string
{
	for(i := len f - 1; i > 0; i--)
		if(f[i] == '/')
			return f[0:i];
	return ".";
}

mac16(key, data: array of byte): array of byte
{
	return hmac(key, data)[0:16];
}

connect(addr: string, k: ref Keys): (ref Sess, string)
{
	kerr := keyserr(k);
	if(kerr != nil)
		return (nil, kerr);
	(ok, c) := sys->dial(addr, nil);
	if(ok < 0)
		return (nil, sys->sprint("can't dial %s: %r", addr));
	s := ref Sess(c.dfd, 0, 0, nil, nil, big 0, big 0, big 0, 0);
	mac1key := sha256(cat(array of byte "mac1", k.server));
	ckey := sha256(cat(array of byte "cookie--", k.server));
	cookie: array of byte;
	# Buffered: a packet that arrives while we are busy with the last
	# (message 2 is two X25519s) waits, rather than being dropped by
	# reader1 (forge1: a forged response made us drop the genuine one).
	pkts := chan[16] of array of byte;
	rpid := chan of int;
	stop := ref Stop(0);
	spawn reader1(s.fd, pkts, rpid, stop);
	reader := <-rpid;
	deadline := sys->millisec() + HSDEADLINE;
	wait := 250;
	ncookies := 0;
	while(sys->millisec() < deadline){
		# A fresh initiation each try (an accepted one would be refused as old).
		mer := randbytes(4);
		if(mer == nil){
			endreader(reader, stop);
			return (nil, sys->sprint("sdg: no random numbers: %r"));
		}
		me := get4(mer, 0);
		(ictr, cerr) := counter(k.ctrfile);
		if(cerr != nil){
			endreader(reader, stop);
			return (nil, cerr);
		}
		(hs, m1) := handshake1(k, ictr);
		if(hs == nil){
			endreader(reader, stop);
			return (nil, "sdg: the server's key gives no shared secret with ours (a low-order point?)");
		}
		p := array[1 + 4] of byte;
		p[0] = byte Pinit;
		put4(p, 1, me);
		p = cat(p, m1);
		p = cat(p, mac16(mac1key, p));
		if(cookie != nil)
			p = cat(p, mac16(cookie, p));
		else
			p = cat(p, array[16] of {* => byte 0});
		sys->write(s.fd, p, len p);
		# Each try replaces the last (the brick keeps the newest), so only
		# the newest try's response is useful: back off until the wait
		# exceeds the round trip, or a slow link would never connect.
		# A timer of this try's own: an earlier try's must not cut this
		# wait short (buffered, so an abandoned one still exits).
		timer := chan[1] of int;
		spawn ticker(timer, wait);
		if(wait < 2000)
			wait *= 2;
		nresp := 0;
	wait:
		for(;;) alt {
		<-timer =>
			wipe(hs);	# this try is over
			break wait;
		r := <-pkts =>
			if(len r == COOKIELEN && int r[0] == Pcookie && get4(r, 1) == me){
				# Under load: retry at once, proving our address.
				ctr := big 0;
				for(i := 0; i < 8; i++)
					ctr |= big r[5+i] << (8*i);
				ck := unseal(ckey, ctr, p[len p - 32:len p - 16], r[13:]);
				if(ck != nil){
					cookie = ck;
					# A cookie restarts the try at once only a few
					# times.  Each restart is a counter kept and three
					# X25519s, and a cookie reply can be made by anyone
					# on the path who has the server's public key: one
					# who answered every initiation with a cookie had
					# us at that, as fast as we could go, until the
					# deadline.  After Maxcookies the next try comes
					# when this one's wait is over.
					if(ncookies++ < Maxcookies){
						wipe(hs);
						break wait;
					}
				}
				continue;
			}
			if(len r == RESPLEN && int r[0] == Presp && get4(r, 5) == me){
				# On a copy: message 2 changes the state before its tag is
				# checked, and a forged response (anyone who saw the
				# initiation has our index) would otherwise spoil it for
				# the genuine one that follows (review 2026-10-30, F1).
				# A response is two X25519s before its tag says whether
				# it is one (the format has no mac on it), and anyone who
				# saw the initiation can send what looks like one: a try
				# looks at Maxresps of them and no more.
				if(++nresp > Maxresps)
					continue;
				h := ref *hs;
				v := handshake2(h, r[9:]);
				if(v == nil || len v != 1 || int v[0] != 1)
					continue;
				wipe(hs);
				hs = h;
				endreader(reader, stop);	# from here on the relay reads the network
				s.me = me;
				# The responder's index is not in the handshake's hash
				# (nor is WireGuard's): one on the path who changes it
				# gets a session that carries nothing, which it has
				# anyway by dropping the packets.
				s.them = get4(r, 1);
				(s.ksend, s.krecv) = split(hs);
				wipe(hs);
				s.lastsend = sys->millisec();
				return (s, nil);
			}
		}
	}
	endreader(reader, stop);
	return (nil, "no handshake response from " + addr);
}

# The handshake's reader is told to stop, then killed.  Where it cannot
# be killed (a name space with no /prog) it was left reading the socket
# beside the relay, for good; told, it ends at its next read, having
# taken at most one packet (which the sender will send again).
Stop: adt {
	v:	int;
};

endreader(pid: int, stop: ref Stop)
{
	stop.v = 1;
	kill(pid);
}

# Datagrams from the network, raw, for the handshake.
reader1(fd: ref Sys->FD, pkts: chan of array of byte, pid: chan of int, stop: ref Stop)
{
	pid <-= sys->pctl(0, nil);
	buf := array[2048] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(stop.v)
			return;
		if(n <= 0){
			# An ICMP error (nobody listening yet) fails one read: keep on.
			sys->sleep(50);
			continue;
		}
		r := array[n] of byte;
		r[0:] = buf[0:n];
		alt {
		pkts <-= r =>
			;
		* =>
			;	# the queue is full, or the handshake is over: drop
		}
	}
}

ticker(c: chan of int, ms: int)
{
	sys->sleep(ms);
	alt {
	c <-= 1 =>
		;
	* =>
		;
	}
}

#
# The relay.
#
Req: adt {
	rid:	int;
	tag:	int;
	typ:	int;	# request type; its ordinary reply is typ+1
	flushing:	int;	# its Tflush is on the way: keep it until the Rflush
	cancels:	int;	# for a Tflush: the tag it cancels (else -1)
	write:	int;	# a Twrite: its outcome is unknown if it times out
	pkt:	array of byte;	# rid || 9P message
	deadline:	int;
	nexttx:	int;
	tries:	int;
	pending:	int;
	heard:	int;
};

relay(addr: string, k: ref Keys, fd: ref Sys->FD): string
{
	(s, err) := connect(addr, k);
	if(s == nil)
		return err;
	reqs := chan of array of byte;
	pkts := chan of array of byte;
	tick := chan of int;
	pids := chan of int;
	spawn pipereader(fd, reqs, pids);
	spawn netreader(s, pkts, pids);
	spawn clock(tick, pids);
	p1 := <-pids;
	p2 := <-pids;
	p3 := <-pids;
	spawn core(s, fd, reqs, pkts, tick, p1 :: p2 :: p3 :: nil);
	return nil;
}

# 9P messages from the mount driver, framed by their size field.
pipereader(fd: ref Sys->FD, reqs: chan of array of byte, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	buf := array[0] of byte;
	tmp := array[Sys->ATOMICIO] of byte;
	for(;;){
		while(len buf >= 4){
			n := get4(buf, 0);
			if(n < 7 || n > MSIZE){
				reqs <-= nil;
				return;
			}
			if(len buf < n)
				break;
			typ := int buf[4];
			if(typ < Tversion || typ > Tmax || (typ & 1) != 0){
				reqs <-= nil;
				return;
			}
			m := array[n] of byte;
			m[0:] = buf[0:n];
			reqs <-= m;
			buf = buf[n:];
		}
		n := sys->read(fd, tmp, len tmp);
		if(n <= 0)
			break;
		buf = cat(buf, tmp[0:n]);
	}
	reqs <-= nil;
}

# Authenticated, fresh packets from the brick: their plaintexts.
netreader(s: ref Sess, pkts: chan of array of byte, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	buf := array[2048] of byte;
	for(;;){
		n := sys->read(s.fd, buf, len buf);
		if(n <= 0){
			# An ICMP error (the brick rebooting, a router's complaint)
			# fails one read; the session goes on.
			sys->sleep(50);
			continue;
		}
		if(n < 13 + 16 || int buf[0] != Pdata || get4(buf, 1) != s.me)
			continue;
		ctr := big 0;
		for(i := 0; i < 8; i++)
			ctr |= big buf[5+i] << (8*i);
		hdr := array[13] of byte;
		hdr[0:] = buf[0:13];
		c := array[n - 13] of byte;
		c[0:] = buf[13:n];
		p := unseal(s.krecv, ctr, hdr, c);
		# (fresh() is the core's: it owns the window; send the counter along)
		if(p == nil || len p < 4)
			continue;
		pc := array[8 + len p] of byte;
		for(i = 0; i < 8; i++)
			pc[i] = byte (ctr >> (8*i));
		pc[8:] = p;
		pkts <-= pc;
	}
}

clock(tick: chan of int, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	for(;;){
		sys->sleep(20);
		tick <-= 1;
	}
}

HANGUP: con 60000;	# no word from the brick this long, requests waiting: the session is gone

WINDOW:	con 64;	# the brick's window of rids (STYX-DGRAM Rev S7)

# May rid be sent?  Not if it is WINDOW or more beyond the oldest request
# that has had neither a reply nor "pending": the brick's floor moves up
# whenever a rid arrives more than WINDOW beyond it, so that one, if lost,
# would be abandoned ("reply gone") before its retransmission came.  At
# LAN rates eight reads in flight send that many in one retransmission.
inwindow(pend: list of ref Req, rid: int): int
{
	oldest := -1;
	for(; pend != nil; pend = tl pend)
		if(!(hd pend).pending && (oldest < 0 || (hd pend).rid < oldest))
			oldest = (hd pend).rid;
	return oldest < 0 || rid - oldest < WINDOW;
}

# send 9P message m as request rid
issue(s: ref Sess, m: array of byte, rid: int, pend: list of ref Req): list of ref Req
{
	typ := int m[4];
	tag := int m[5] | int m[6] << 8;
	if(typ == Tversion && len m >= 11 && get4(m, 7) > MSIZE)
		put4(m, 7, MSIZE);	# one datagram
	cancels := -1;
	if(typ == Tflush && len m >= 9){
		# Stop retransmitting the flushed request, but keep it: if
		# its reply comes before the Rflush, 9P lets it through.
		cancels = int m[7] | int m[8] << 8;
		for(l := pend; l != nil; l = tl l)
			if((hd l).tag == cancels)
				(hd l).flushing = 1;
	}
	now := sys->millisec();
	r := ref Req(rid, tag, typ, 0, cancels, typ == Twrite, cat(le4(rid), m), now + DEADLINE, now + RTO, 1, 0, now);
	s.send(r.pkt);
	return r :: pend;
}

core(s: ref Sess, fd: ref Sys->FD, reqs, pkts: chan of array of byte, tick: chan of int, pids: list of int)
{
	pend: list of ref Req;
	held: list of array of byte;	# requests waiting for the window, newest first
	rid := 0;
	heard := sys->millisec();	# the last authenticated packet
	for(;;){
	alt {
	m := <-reqs =>
		if(m == nil){		# unmounted
			killall(pids);
			return;
		}
		if(held == nil && inwindow(pend, rid+1)){
			rid++;
			pend = issue(s, m, rid, pend);
		}else
			held = m :: held;
	pc := <-pkts =>
		ctr := big 0;
		for(i := 0; i < 8; i++)
			ctr |= big pc[i] << (8*i);
		if(!s.fresh(ctr))
			continue;
		heard = sys->millisec();
		p := pc[8:];
		id := get4(p, 0);
		for(l := pend; l != nil; l = tl l){
			r := hd l;
			if(r.rid != id)
				continue;
			if(len p == 4){		# pending: received, waiting for data
				r.pending = 1;
				r.heard = sys->millisec();
				r.nexttx = r.heard + KEEP;
			}else if(len p == 5 && int p[4] == 0){
				# gone: the brick will never run this rid (it ran and
				# its reply has left the cache, or it was abandoned)
				pend = remove(pend, r);
				if(r.cancels >= 0){	# a Tflush cannot fail: answer it
					rf := array[7] of {byte 7, byte 0, byte 0, byte 0, byte Rflushtype, byte r.tag, byte (r.tag>>8)};
					sys->write(fd, rf, len rf);
					pend = drop(pend, r.cancels, 1);
				}else if(r.write)
					rerror(fd, r.tag, "outcome unknown: reply gone");
				else
					rerror(fd, r.tag, "reply gone");
			}else{
				m := p[4:];
				# Authentication is not framing.  Refuse an ambiguous 9P
				# message rather than desynchronising the mount byte stream.
				if(len m < 7 || len m > MSIZE || get4(m, 0) != len m ||
				   (int m[5] | int m[6] << 8) != r.tag ||
				   (int m[4] != Rerror && int m[4] != r.typ + 1)){
					killall(pids);
					return;
				}
				if(sys->write(fd, m, len m) != len m){
					killall(pids);
					return;
				}
				pend = remove(pend, r);
				if(r.cancels >= 0)	# the Rflush: the flushed request is done
					pend = drop(pend, r.cancels, 1);
			}
			break;
		}
	<-tick =>
		now := sys->millisec();
		if(pend != nil && now - heard > HANGUP){
			# Nothing authenticated for a minute while requests wait: the
			# brick rebooted, or another commander took over.  Its 9P
			# state is gone either way, so hang up: callers get an error
			# and can mount again, rather than timing out for ever.
			killall(pids);
			return;
		}
		for(l := pend; l != nil; l = tl l){
			r := hd l;
			if(r.flushing){
				if(now >= r.deadline + DEADLINE)
					pend = remove(pend, r);	# no Rflush either: give up quietly
				continue;
			}
			if(r.pending && now - r.heard > LIVE){
				rerror(fd, r.tag, "link down");
				pend = remove(pend, r);
			}else if(!r.pending && now >= r.deadline){
				if(r.write)
					rerror(fd, r.tag, "outcome unknown: timed out");
				else
					rerror(fd, r.tag, "timed out");
				pend = remove(pend, r);
			}else if(now >= r.nexttx){
				s.send(r.pkt);	# the same request, a new packet
				r.tries++;
				if(r.pending)
					r.nexttx = now + KEEP;
				else
					r.nexttx = now + rto(r.tries);
			}
		}
		if(now - s.lastsend > IDLE)
			s.send(le4(0));		# keepalive: rid 0 is never a request
	}
		# what the window now allows of what was held, oldest first
		while(held != nil && inwindow(pend, rid+1)){
			o: list of array of byte;
			for(h := held; tl h != nil; h = tl h)
				o = hd h :: o;
			rid++;
			pend = issue(s, hd h, rid, pend);
			held = nil;
			for(; o != nil; o = tl o)
				held = hd o :: held;
		}
	}
}

killall(pids: list of int)
{
	for(; pids != nil; pids = tl pids)
		kill(hd pids);
}

# Five fast retransmissions, then backing off by 1.5x to RTOMAX.
rto(tries: int): int
{
	t := RTO;
	for(i := 5; i < tries && t < RTOMAX; i++)
		t = t * 3 / 2;
	if(t > RTOMAX)
		t = RTOMAX;
	return t;
}

rerror(fd: ref Sys->FD, tag: int, msg: string)
{
	e := array of byte msg;
	m := array[4 + 1 + 2 + 2 + len e] of byte;
	put4(m, 0, len m);
	m[4] = byte Rerror;
	m[5] = byte tag;
	m[6] = byte (tag >> 8);
	m[7] = byte len e;
	m[8] = byte (len e >> 8);
	m[9:] = e;
	sys->write(fd, m, len m);
}

# Remove requests with tag (only those being flushed, if flushing).
drop(l: list of ref Req, tag: int, flushing: int): list of ref Req
{
	r: list of ref Req;
	for(; l != nil; l = tl l)
		if((hd l).tag != tag || (flushing && !(hd l).flushing))
			r = hd l :: r;
	return r;
}

remove(l: list of ref Req, x: ref Req): list of ref Req
{
	r: list of ref Req;
	for(; l != nil; l = tl l)
		if(hd l != x)
			r = hd l :: r;
	return r;
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

cat(a, b: array of byte): array of byte
{
	r := array[len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

get4(a: array of byte, o: int): int
{
	return int a[o] | int a[o+1] << 8 | int a[o+2] << 16 | int a[o+3] << 24;
}

put4(a: array of byte, o: int, v: int)
{
	a[o] = byte v;
	a[o+1] = byte (v >> 8);
	a[o+2] = byte (v >> 16);
	a[o+3] = byte (v >> 24);
}

le4(v: int): array of byte
{
	a := array[4] of byte;
	put4(a, 0, v);
	return a;
}
