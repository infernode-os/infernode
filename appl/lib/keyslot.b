implement Keyslot;

#
# A secret wrapped once for each thing that may open it, as LUKS does a
# disk's key; keyslot(2) has the format, exactly.  The slots are for
# whoever keeps the secret to store: this writes no file.
#
# A device is whatever serves derive (docs/second-factor-auth.md) in the
# directory a slot names: a YubiKey's #h, or the same files mounted from
# elsewhere.  It is told the credential and the salt, and never the part
# or the wrapped secret, so what it gives does not open the slot by
# itself; nor does the slot without it.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "keyring.m";
	kr: Keyring;
include "security.m";
	random: Random;
include "string.m";
	str: String;
include "daytime.m";
	daytime: Daytime;
include "twofa.m";
	twofa: Twofa;
include "keyslot.m";

Nonce: con 12;
Tag: con 16;
Partsize: con 32;
Info: con "infernode slot 1";

init(): string
{
	if(twofa != nil)
		return nil;
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	random = load Random Random->PATH;
	str = load String String->PATH;
	daytime = load Daytime Daytime->PATH;
	t := load Twofa Twofa->PATH;
	if(kr == nil || random == nil || str == nil || daytime == nil || t == nil)
		return sprint("keyslot: cannot load a module: %r");
	t->init();
	twofa = t;
	return nil;
}

clear(d: array of byte)
{
	for(i := 0; i < len d; i++)
		d[i] = byte 0;
}

hex(d: array of byte): string
{
	s := "";
	for(i := 0; i < len d; i++)
		s += sprint("%.2ux", int d[i]);
	return s;
}

unhex(s: string): array of byte
{
	if(len s % 2 != 0)
		return nil;
	d := array[len s/2] of byte;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= '0' && c <= '9')
			c -= '0';
		else if(c >= 'a' && c <= 'f')
			c -= 'a'-10;
		else if(c >= 'A' && c <= 'F')
			c -= 'A'-10;
		else
			return nil;
		if(i % 2 == 0)
			d[i/2] = byte (c<<4);
		else
			d[i/2] |= byte c;
	}
	return d;
}

# From HMAC_DRBG (SP 800-90A) over the host's generator, as Keyring's keys
# are: /dev/random is made of the clock's jitter, and takes seconds.
rand(n: int): (array of byte, string)
{
	{
		b := random->randombuf(Random->NotQuiteRandom, n);
		if(len b == n)
			return (b, nil);
	} exception e {
	"*" =>
		return (nil, "no random numbers: " + e);
	}
	return (nil, "no random numbers");
}

hkdf(salt, ikm: array of byte, info: string, n: int): array of byte
{
	prk := array[Keyring->SHA384dlen] of byte;
	kr->hmac_sha384(ikm, len ikm, salt, prk, nil);
	i := array of byte info;
	d := array[len i+1] of byte;
	d[0:] = i;
	d[len i] = byte 1;
	okm := array[Keyring->SHA384dlen] of byte;
	kr->hmac_sha384(d, len d, prk, okm, nil);
	clear(prk);
	out := array[n] of byte;
	out[0:] = okm[0:n];
	clear(okm);
	return out;
}

# all of a slot but what is wrapped
head(s: ref Slot): string
{
	pin := "nopin";
	if(s.pin)
		pin = "pin";
	dir := "-";
	cred := "-";
	salt := "-";
	if(s.kind == "device"){
		dir = str->quoted(s.dir :: nil);
		cred = s.cred;
		salt = hex(s.salt);
	}
	if(s.kind == "password"){
		cred = s.cred;
		salt = hex(s.salt);
	}
	return sprint("slot %s %s %bd %s %s %s %s %s", str->quoted(s.name :: nil), s.kind, s.made,
		pin, dir, cred, salt, hex(s.part));
}

Slot.text(s: self ref Slot): string
{
	return head(s) + " " + hex(s.wrapped);
}

Slot.parse(line: string): ref Slot
{
	f := array[10] of string;
	n := 0;
	for(l := str->unquoted(line); l != nil; l = tl l){
		if(n == len f)
			return nil;
		f[n++] = hd l;
	}
	if(n != len f || f[0] != "slot" || nameok(f[1]) != nil || f[4] != "pin" && f[4] != "nopin")
		return nil;
	if(f[3] == nil || len f[3] > 15)
		return nil;
	for(i := 0; i < len f[3]; i++)
		if(f[3][i] < '0' || f[3][i] > '9')
			return nil;
	s := ref Slot(f[1], f[2], big f[3], f[4] == "pin", nil, nil, nil, unhex(f[8]), unhex(f[9]));
	if(len s.part != Partsize || len s.wrapped != Secretsize+Tag)
		return nil;
	case s.kind {
	"device" =>
		s.dir = f[5];
		s.cred = f[6];
		s.salt = unhex(f[7]);
		if(dirok(s.dir) != nil || len s.salt != 32 || len unhex(s.cred) == 0)
			return nil;
	"recovery" =>
		if(s.pin || f[5] != "-" || f[6] != "-" || f[7] != "-")
			return nil;
	"password" =>
		s.cred = f[6];
		s.salt = unhex(f[7]);
		if(s.pin || f[5] != "-" || len s.salt != 32 || iterations(s.cred) == 0)
			return nil;
	* =>
		return nil;
	}
	return s;
}

plain(s: string, max: int): int
{
	if(s == nil || len s > max)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] >= 16r7f && s[i] < 16ra0)
			return 0;
	return 1;
}

nameok(s: string): string
{
	if(!plain(s, 64))
		return "a slot's name is 1 to 64 characters, none of them control characters";
	return nil;
}

dirok(s: string): string
{
	if(!plain(s, 256) || s[0] != '/')
		return "a device's directory is a path from /";
	return nil;
}

# AES-256-GCM of the secret, the rest of the slot and the volume its
# associated data.  The key and nonce are used this once: the part is new
# with each slot.
gcm(s: ref Slot, vol: string, ikm: array of byte): (ref Keyring->AESGCMstate, array of byte)
{
	kn := hkdf(s.part, ikm, Info, 32+Nonce);
	st := kr->aesgcmsetup(kn[0:32], kn[32:]);
	clear(kn);
	return (st, array of byte (vol + "\n" + head(s)));
}

wrap(s: ref Slot, vol: string, ikm, secret: array of byte): string
{
	if(len secret != Secretsize)
		return sprint("a secret is %d bytes, not %d", Secretsize, len secret);
	(st, aad) := gcm(s, vol, ikm);
	if(st == nil)
		return "cannot set up AES-GCM";
	(c, tag) := kr->aesgcmencrypt(st, secret, aad);
	if(len c != Secretsize || len tag != Tag)
		return "AES-GCM encryption failed";
	s.wrapped = array[Secretsize+Tag] of byte;
	s.wrapped[0:] = c;
	s.wrapped[Secretsize:] = tag;
	# opened as it will be, before anyone relies on it
	t := Slot.parse(s.text());
	if(t == nil)
		return "the slot does not read back";
	d := unwrap(t, vol, ikm);
	if(d == nil)
		return "the slot does not open";
	bad := 0;
	for(i := 0; i < Secretsize; i++)
		bad |= int (d[i] ^ secret[i]);
	clear(d);
	if(bad)
		return "the slot opens to something else";
	return nil;
}

unwrap(s: ref Slot, vol: string, ikm: array of byte): array of byte
{
	(st, aad) := gcm(s, vol, ikm);
	if(st == nil)
		return nil;
	return kr->aesgcmdecrypt(st, s.wrapped[0:Secretsize], aad, s.wrapped[Secretsize:]);
}

device(vol, name, dir: string, secret: array of byte, pin: string, ms: int): (ref Slot, string)
{
	err := nameok(name);
	if(err == nil)
		err = dirok(dir);
	if(err != nil)
		return (nil, err);
	(b, rerr) := rand(32+Partsize);
	if(rerr != nil)
		return (nil, rerr);
	(cred, nil, eerr) := ask(dir, nil, nil, pin, ms);
	if(eerr != nil)
		return (nil, eerr);
	if(len unhex(cred) == 0)
		return (nil, dir + " gave no credential");
	s := ref Slot(name, "device", big daytime->now(), pin != nil, dir, cred, b[0:32], b[32:], nil);
	(nil, r, derr) := ask(dir, cred, s.salt, pin, ms);
	if(derr != nil)
		return (nil, derr);
	err = wrap(s, vol, r, secret);
	clear(r);
	if(err != nil)
		return (nil, err);
	return (s, nil);
}

open(s: ref Slot, vol, pin: string, ms: int): (array of byte, string)
{
	if(s.kind != "device")
		return (nil, "slot " + s.name + " is not a device's");
	if(!s.pin)
		pin = nil;
	else if(pin == nil)
		return (nil, "slot " + s.name + " needs the device's PIN");
	(nil, r, err) := ask(s.dir, s.cred, s.salt, pin, ms);
	if(err != nil)
		return (nil, err);
	d := unwrap(s, vol, r);
	clear(r);
	if(d == nil)
		return (nil, "slot " + s.name + " does not open with what " + s.dir + " gave, or was changed");
	return (d, nil);
}

# What the device says: a new credential if there is none, else what it
# derives.  It waits for a person, or for a machine that has gone, so it is
# asked by a process that can be left behind.
ask(dir, cred: string, salt: array of byte, pin: string, ms: int): (string, array of byte, string)
{
	pidc := chan of int;
	reply := chan[1] of (string, array of byte, string);
	timeout := chan[1] of int;
	spawn asker(pidc, reply, dir, cred, salt, pin);
	pid := <-pidc;
	spawn timer(pidc, timeout, ms);
	tpid := <-pidc;
	alt {
	r := <-reply =>
		kill(tpid);
		return r;
	<-timeout =>
		kill(pid);
		return (nil, nil, sprint("%s: no answer in %d seconds", dir, (ms+999)/1000));
	}
}

asker(pidc: chan of int, reply: chan of (string, array of byte, string), dir, cred: string, salt: array of byte, pin: string)
{
	pidc <-= sys->pctl(0, nil);
	r: array of byte;
	err: string;
	if(cred == nil)
		(cred, err) = twofa->enrollin(dir, pin);
	else {
		(r, err) = twofa->derivein(dir, cred, salt, pin);
		if(err == nil && len r < 32)
			err = "gave too little to make a key of";
	}
	if(err != nil)
		reply <-= (nil, nil, dir + ": " + err);
	else
		reply <-= (cred, r, nil);
}

timer(pidc: chan of int, c: chan of int, ms: int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(ms);
	c <-= 1;
}

kill(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

recovery(vol, name: string, secret: array of byte): (ref Slot, string, string)
{
	if((err := nameok(name)) != nil)
		return (nil, nil, err);
	(b, rerr) := rand(Secretsize+Partsize);
	if(rerr != nil)
		return (nil, nil, rerr);
	key := b[0:Secretsize];
	s := ref Slot(name, "recovery", big daytime->now(), 0, nil, nil, nil, b[Secretsize:], nil);
	err = wrap(s, vol, key, secret);
	if(err != nil)
		return (nil, nil, err);
	t := hex(key) + hex(check(key));
	clear(key);
	r := "";
	for(i := 0; i < len t; i += 4){
		if(i > 0)
			r += "-";
		r += t[i:i+4];
	}
	return (s, r, nil);
}

# two bytes of a digest catch a slip in copying a key out
check(key: array of byte): array of byte
{
	d := array[Keyring->SHA384dlen] of byte;
	kr->sha384(key, len key, d, nil);
	return d[0:2];
}

recover(s: ref Slot, vol, text: string): (array of byte, string)
{
	if(s.kind != "recovery")
		return (nil, "slot " + s.name + " is not a recovery key's");
	t := "";
	for(i := 0; i < len text; i++)
		if(text[i] != '-' && text[i] != ' ' && text[i] != '\n' && text[i] != '\t' && text[i] != '\r')
			t[len t] = text[i];
	b := unhex(t);
	if(len b != Secretsize+2)
		return (nil, "that is not a recovery key");
	c := check(b[0:Secretsize]);
	if(c[0] != b[Secretsize] || c[1] != b[Secretsize+1])
		return (nil, "the recovery key was not copied right");
	d := unwrap(s, vol, b[0:Secretsize]);
	clear(b);
	if(d == nil)
		return (nil, "slot " + s.name + " is not that recovery key's, or was changed");
	return (d, nil);
}

# The iterations a password slot names: a decimal number from Itermin to
# Itermax, written one way; 0 for anything else.  They are read before
# the slot is known to be whole (the tag covers them, but is checked
# with the key they make), so what a changed slot can ask for is bounded:
# too few would be refused by the tag, too many would be a long wait.
Itermin: con 100000;
Itermax: con 5000000;

iterations(s: string): int
{
	if(s == nil || len s > 7 || s[0] == '0')
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	n := int s;
	if(n < Itermin || n > Itermax)
		return 0;
	return n;
}

# PBKDF2 (RFC 8018 5.2, SP 800-132) with HMAC-SHA-384, one block: 48
# bytes.  The salt is the slot's, after what says what it is for.
pbkdf2(pass: string, salt: array of byte, iter: int): array of byte
{
	p := array of byte pass;
	label := array of byte "keyslot password 1";
	u := array[len label + 1 + len salt + 4] of byte;
	u[0:] = label;
	u[len label] = byte 0;
	u[len label+1:] = salt;
	u[len u-4:] = array[] of {byte 0, byte 0, byte 0, byte 1};
	t := array[Keyring->SHA384dlen] of byte;
	kr->hmac_sha384(u, len u, p, t, nil);
	u = array[Keyring->SHA384dlen] of byte;
	u[0:] = t;
	v := array[Keyring->SHA384dlen] of byte;
	for(i := 1; i < iter; i++){
		kr->hmac_sha384(u, len u, p, v, nil);
		for(j := 0; j < len t; j++)
			t[j] ^= v[j];
		(u, v) = (v, u);
	}
	clear(u);
	clear(v);
	clear(p);
	return t;
}

password(vol, name, pass: string, secret: array of byte): (ref Slot, string)
{
	if((err := nameok(name)) != nil)
		return (nil, err);
	if(len pass < Passmin)
		return (nil, sprint("a password is at least %d characters", Passmin));
	(b, rerr) := rand(32+Partsize);
	if(rerr != nil)
		return (nil, rerr);
	s := ref Slot(name, "password", big daytime->now(), 0, nil, string Passiter, b[0:32], b[32:], nil);
	k := pbkdf2(pass, s.salt, Passiter);
	err = wrap(s, vol, k, secret);
	clear(k);
	if(err != nil)
		return (nil, err);
	return (s, nil);
}

passopen(s: ref Slot, vol, pass: string): (array of byte, string)
{
	if(s.kind != "password")
		return (nil, "slot " + s.name + " is not a password's");
	n := iterations(s.cred);
	if(n == 0 || len s.salt != 32)
		return (nil, "slot " + s.name + " is not a password slot as one is made");
	if(pass == nil)
		return (nil, "no password given");
	k := pbkdf2(pass, s.salt, n);
	d := unwrap(s, vol, k);
	clear(k);
	if(d == nil)
		return (nil, "slot " + s.name + " is not that password's, or was changed");
	return (d, nil);
}

# The shared secret is new with each, so its key and nonce are used once.
# The ciphertext it came in is in the associated data.
sealgcm(ss: array of byte, what: string, ct: array of byte): (ref Keyring->AESGCMstate, array of byte)
{
	kn := hkdf(array of byte "infernode seal 1", ss, "key", 32+Nonce);
	st := kr->aesgcmsetup(kn[0:32], kn[32:]);
	clear(kn);
	w := array of byte (what + "\n");
	aad := array[len w + len ct] of byte;
	aad[0:] = w;
	aad[len w:] = ct;
	return (st, aad);
}

seal(pk: array of byte, what: string, d: array of byte): (array of byte, string)
{
	ct, ss: array of byte;
	{
		(ct, ss) = kr->mlkem1024_encaps(pk);
	} exception e {
	"*" =>
		return (nil, "cannot seal to that public key: " + e);
	}
	if(len ct != Keyring->MLKEM1024_CTLEN)
		return (nil, "cannot seal to that public key");
	(st, aad) := sealgcm(ss, what, ct);
	clear(ss);
	if(st == nil)
		return (nil, "cannot set up AES-GCM");
	(c, tag) := kr->aesgcmencrypt(st, d, aad);
	if(len c != len d || len tag != Tag)
		return (nil, "AES-GCM encryption failed");
	r := array[len ct+len c+Tag] of byte;
	r[0:] = ct;
	r[len ct:] = c;
	r[len ct+len c:] = tag;
	return (r, nil);
}

unseal(sk: array of byte, what: string, c: array of byte): (array of byte, string)
{
	n := Keyring->MLKEM1024_CTLEN;
	if(len c < n+Tag)
		return (nil, what + ": cut short");
	ss: array of byte;
	{
		ss = kr->mlkem1024_decaps(sk, c[0:n]);
	} exception e {
	"*" =>
		return (nil, what + ": not opened: " + e);
	}
	if(ss == nil)
		return (nil, what + ": not opened");
	(st, aad) := sealgcm(ss, what, c[0:n]);
	clear(ss);
	if(st == nil)
		return (nil, "cannot set up AES-GCM");
	d := kr->aesgcmdecrypt(st, c[n:len c-Tag], aad, c[len c-Tag:]);
	if(d == nil)
		return (nil, what + ": not sealed to this key, or changed");
	return (d, nil);
}
