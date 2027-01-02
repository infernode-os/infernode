implement Diskcrypt;

#
# An encrypted volume: a device, a partition or a file whose data is
# XTS-AES-256 (SP 800-38E) under a key that opens through keyslot(2)'s
# slots.  diskcrypt(4) serves one.
#
# On the device:
#
#	0		the header, 64K
#	1M		the data, datalen bytes, in 4096-byte units
#	backup		the header again, 64K, at the device's end
#
# A header is text, a line each, then zero bytes to 64K:
#
#	diskcrypt 1 id gen unit dataoff datalen backup
#	slot ...			(keyslot(2), two or more)
#	check hmac
#
# Each slot gives the volume's secret, 32 random bytes kept nowhere
# else.  By HKDF-SHA-384 with the salt "infernode diskcrypt 1" it makes
#
#	info "xts 1 id", "xts 2 id"	the two halves of the XTS key
#	info "check"			the key of check, HMAC-SHA-384 of
#					every byte of the header before it
#
# so a header is taken only with the secret that made it, and none of
# its numbers is believed before that.  Unit n of the data, numbered
# from 0, is enciphered by the number n.
#
# The header is written twice so that one write that is cut short, or
# the start of a disk written over, does not lose the volume: the copy
# at the end first, read back, then the first.  The copy with the
# greater gen that checks is the header, and the other is made the same
# when the volume is next opened to write.
#
# What this does not do: XTS does not authenticate.  A unit changed on
# the device decrypts to noise in the blocks changed, and an old unit
# put back decrypts to what it was.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "keyring.m";
	kr: Keyring;
include "security.m";
	random: Random;
include "string.m";
	str: String;
include "factotum.m";
	factotum: Factotum;
include "keyslot.m";
	ks: Keyslot;
	login: Login;
	Slot: import ks;
include "diskcrypt.m";

Salt: con "infernode diskcrypt 1";
Secret: con Keyslot->Secretsize;
FACTOTUM: con "/mnt/factotum/ctl";

init(): string
{
	if(ks != nil)
		return nil;
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	random = load Random Random->PATH;
	str = load String String->PATH;
	factotum = load Factotum Factotum->PATH;
	if(kr == nil || random == nil || str == nil || factotum == nil)
		return sprint("diskcrypt: cannot load a module: %r");
	factotum->init();
	k := load Keyslot Keyslot->PATH;
	if(k == nil)
		return sprint("diskcrypt: cannot load %s: %r", Keyslot->PATH);
	if((err := k->init()) != nil)
		return err;
	ks = k;
	return nil;
}

hex(d: array of byte): string
{
	h := "0123456789abcdef";
	s := "";
	for(i := 0; i < len d; i++){
		s[len s] = h[int d[i]>>4];
		s[len s] = h[int d[i]&15];
	}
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
		else
			return nil;
		if(i % 2 == 0)
			d[i/2] = byte (c<<4);
		else
			d[i/2] |= byte c;
	}
	return d;
}

ishex(s: string, n: int): int
{
	return len s == 2*n && unhex(s) != nil;
}

# a number as the header writes one: digits alone, and not many
number(s: string): big
{
	if(s == nil || len s > 18 || len s > 1 && s[0] == '0')
		return big -1;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return big -1;
	return big s;
}

samestr(a, b: string): int
{
	if(len a != len b)
		return 0;
	v := 0;
	for(i := 0; i < len a; i++)
		v |= a[i] ^ b[i];
	return v == 0;
}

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

# the header's lines before check
body(h: ref Header): string
{
	s := sprint("diskcrypt 1 %s %d %d %bd %bd %bd\n", h.id, h.gen, h.unit, h.dataoff, h.datalen, h.backup);
	for(l := h.slots; l != nil; l = tl l)
		s += (hd l).text() + "\n";
	return s;
}

checkof(h: ref Header, secret: array of byte): string
{
	key := ks->hkdf(array of byte Salt, secret, "check", 48);
	d := array of byte body(h);
	digest := array[Keyring->SHA384dlen] of byte;
	kr->hmac_sha384(d, len d, key, digest, nil);
	ks->clear(key);
	return hex(digest);
}

pack(h: ref Header): (array of byte, string)
{
	t := array of byte (body(h) + "check " + h.check + "\n");
	if(len t >= Hdrsize)
		return (nil, "too many slots for a header");
	b := array[Hdrsize] of {* => byte 0};
	b[0:] = t;
	return (b, nil);
}

# What a copy says, if it is a header's shape; nothing in it is believed.
parse(b: array of byte): ref Header
{
	for(n := 0; n < len b && b[n] != byte 0; n++)
		;
	for(i := n; i < len b; i++)
		if(b[i] != byte 0)
			return nil;
	if(n == 0 || b[n-1] != byte '\n')
		return nil;
	(nil, lines) := sys->tokenize(string b[0:n], "\n");
	if(len lines < 2)
		return nil;
	f := str->unquoted(hd lines);
	if(len f != 8 || hd f != "diskcrypt" || hd tl f != "1")
		return nil;
	f = tl tl f;
	h := ref Header;
	h.id = hd f; f = tl f;
	gen := number(hd f); f = tl f;
	unit := number(hd f); f = tl f;
	h.dataoff = number(hd f); f = tl f;
	h.datalen = number(hd f); f = tl f;
	h.backup = number(hd f);
	if(!ishex(h.id, 8) || gen < big 1 || gen > big 16r7ffffffe || unit != big Unit ||
	   h.dataoff < big Hdrsize || h.dataoff % big Unit != big 0 ||
	   h.datalen < big Unit || h.datalen % big Unit != big 0 ||
	   h.backup % big Hdrsize != big 0 || h.dataoff + h.datalen > h.backup)
		return nil;
	h.gen = int gen;
	h.unit = int unit;
	slots: list of ref Slot;
	for(lines = tl lines; lines != nil; lines = tl lines){
		l := hd lines;
		if(len l > 5 && l[0:5] == "slot "){
			s := Slot.parse(l);
			if(s == nil || h.check != nil || len slots >= Maxslots)
				return nil;
			for(o := slots; o != nil; o = tl o)
				if((hd o).name == s.name)
					return nil;
			slots = s :: slots;
		}else if(len l > 6 && l[0:6] == "check " && h.check == nil && ishex(l[6:], Keyring->SHA384dlen))
			h.check = l[6:];
		else
			return nil;
	}
	if(h.check == nil || slots == nil)
		return nil;
	for(; slots != nil; slots = tl slots)
		h.slots = hd slots :: h.slots;
	return h;
}

devsize(fd: ref Sys->FD): big
{
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return big -1;
	return d.length;
}

# where the second copy goes on a device of that size
atend(size: big): big
{
	return (size/big Hdrsize - big 1) * big Hdrsize;
}

readinto(fd: ref Sys->FD, off: big, b: array of byte, n: int): int
{
	for(got := 0; got < n; ){
		m := sys->pread(fd, b[got:], n-got, off + big got);
		if(m <= 0){
			if(m == 0)
				sys->werrstr("the device ends before the volume does");
			return 0;
		}
		got += m;
	}
	return 1;
}

readat(fd: ref Sys->FD, off: big, n: int): array of byte
{
	b := array[n] of byte;
	if(!readinto(fd, off, b, n))
		return nil;
	return b;
}

writeat(fd: ref Sys->FD, off: big, b: array of byte): int
{
	return sys->pwrite(fd, b, len b, off) == len b;
}

copyat(fd: ref Sys->FD, off, size: big): ref Header
{
	if(off < big 0 || off + big Hdrsize > size)
		return nil;
	b := readat(fd, off, Hdrsize);
	if(b == nil)
		return nil;
	h := parse(b);
	if(h != nil && (h.backup + big Hdrsize > size || off != big 0 && off != h.backup))
		return nil;
	return h;
}

# the copies there are, the newer first; the first copy before the
# second when they are as new as each other
copies(fd: ref Sys->FD, size: big): list of ref Header
{
	a := copyat(fd, big 0, size);
	b: ref Header;
	if(a != nil)
		b = copyat(fd, a.backup, size);
	if(b == nil)
		b = copyat(fd, atend(size), size);
	if(a == nil && b == nil)
		return nil;
	if(a == nil)
		return b :: nil;
	if(b == nil)
		return a :: nil;
	if(b.gen > a.gen)
		return b :: a :: nil;
	return a :: b :: nil;
}

headers(dev: string): (list of ref Header, string)
{
	fd := sys->open(dev, Sys->OREAD);
	if(fd == nil)
		return (nil, sprint("%s: %r", dev));
	size := devsize(fd);
	if(size < big Minsize)
		return (nil, dev + ": too small to be a volume");
	l := copies(fd, size);
	if(l == nil)
		return (nil, dev + ": not an encrypted volume");
	return (l, nil);
}

# both copies, the one at the end first, each read back
writecopies(fd: ref Sys->FD, h: ref Header): string
{
	(b, err) := pack(h);
	if(err != nil)
		return err;
	offs := array[] of {h.backup, big 0};
	for(i := 0; i < len offs; i++){
		if(!writeat(fd, offs[i], b))
			return sprint("writing the header: %r");
		r := readat(fd, offs[i], Hdrsize);
		if(r == nil || !samebytes(r, b))
			return "the header was written and does not read back";
	}
	return nil;
}

xtsof(id: string, secret: array of byte): ref Keyring->AESXTSstate
{
	key := array[Keyring->AESXTSkeylen] of byte;
	a := ks->hkdf(array of byte Salt, secret, "xts 1 " + id, 32);
	b := ks->hkdf(array of byte Salt, secret, "xts 2 " + id, 32);
	key[0:] = a;
	key[32:] = b;
	s: ref Keyring->AESXTSstate;
	{
		s = kr->aesxtssetup(key);
	} exception {
	"*" =>
		s = nil;
	}
	ks->clear(a);
	ks->clear(b);
	ks->clear(key);
	return s;
}

samebytes(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

iszero(b: array of byte): int
{
	for(i := 0; i < len b; i++)
		if(b[i] != byte 0)
			return 0;
	return 1;
}

create(dev: string, force: int): (ref Vol, array of byte, list of string, string)
{
	fd := sys->open(dev, Sys->ORDWR);
	if(fd == nil)
		return (nil, nil, nil, sprint("%s: %r", dev));
	size := devsize(fd);
	if(size < big Minsize)
		return (nil, nil, nil, sprint("%s: %bd bytes: a volume is at least %d", dev, size, Minsize));
	if(copies(fd, size) != nil)
		return (nil, nil, nil, dev + ": an encrypted volume already");
	if(!force){
		b := readat(fd, big 0, Hdrsize);
		if(b == nil)
			return (nil, nil, nil, sprint("%s: %r", dev));
		if(!iszero(b))
			return (nil, nil, nil, dev + ": not empty: what it holds would be lost");
	}
	(r, err) := rand(8+Secret);
	if(err != nil)
		return (nil, nil, nil, err);
	h := ref Header;
	h.id = hex(r[0:8]);
	h.gen = 1;
	h.unit = Unit;
	h.dataoff = big Dataoff;
	h.backup = atend(size);
	h.datalen = (h.backup - h.dataoff) / big Unit * big Unit;
	secret := array[Secret] of byte;
	secret[0:] = r[8:];
	ks->clear(r);
	texts: list of string;
	for(i := Keyslot->Least; i > 0; i--){
		(s, t, e) := ks->recovery(h.id, "recovery" + string i, secret);
		if(e != nil)
			return (nil, nil, nil, e);
		h.slots = s :: h.slots;
		texts = t :: texts;
	}
	h.check = checkof(h, secret);
	if((err = writecopies(fd, h)) != nil)
		return (nil, nil, nil, dev + ": " + err);
	v: ref Vol;
	(v, err) = open(dev, secret, 0);
	if(err != nil)
		return (nil, nil, nil, err);
	return (v, secret, texts, nil);
}

open(dev: string, secret: array of byte, rdonly: int): (ref Vol, string)
{
	if(len secret != Secret)
		return (nil, "not a volume's secret");
	mode := Sys->ORDWR;
	if(rdonly)
		mode = Sys->OREAD;
	fd := sys->open(dev, mode);
	if(fd == nil)
		return (nil, sprint("%s: %r", dev));
	size := devsize(fd);
	l := copies(fd, size);
	if(l == nil)
		return (nil, dev + ": not an encrypted volume");
	h: ref Header;
	n := 0;
	for(c := l; c != nil; c = tl c)
		if(samestr((hd c).check, checkof(hd c, secret))){
			if(h == nil)
				h = hd c;
			if((hd c).gen == h.gen && (hd c).check == h.check)
				n++;
		}
	if(h == nil)
		return (nil, dev + ": that is not its key, or its header was changed");
	v := ref Vol(dev, fd, h, xtsof(h.id, secret), rdonly);
	if(v.xts == nil)
		return (nil, dev + ": cannot make its key");
	# the other copy is missing, damaged or older: made the same
	if(n < 2 && !rdonly && (err := writecopies(fd, h)) != nil)
		return (nil, dev + ": " + err);
	return (v, nil);
}

Vol.setslots(v: self ref Vol, secret: array of byte, slots: list of ref Slot): string
{
	if(v.rdonly)
		return v.dev + ": open to read only";
	if(!samestr(v.hdr.check, checkof(v.hdr, secret)))
		return v.dev + ": that is not its key";
	if(len slots < Keyslot->Least)
		return sprint("a volume keeps %d slots, so that losing one does not lose it", Keyslot->Least);
	if(len slots > Maxslots)
		return sprint("a volume has at most %d slots", Maxslots);
	h := ref *v.hdr;
	h.slots = slots;
	h.gen++;
	h.check = checkof(h, secret);
	(nil, err) := pack(h);
	if(err == nil)
		err = writecopies(v.fd, h);
	if(err != nil)
		return v.dev + ": " + err;
	v.hdr = h;
	return nil;
}

# The units that hold [off, off+n), read and deciphered.
span(v: ref Vol, n: int, off: big): (array of byte, big, string)
{
	first := off / big Unit;
	last := (off + big n - big 1) / big Unit;
	b := readat(v.fd, v.hdr.dataoff + first * big Unit, int (last-first+big 1) * Unit);
	if(b == nil)
		return (nil, big 0, sprint("%s: reading: %r", v.dev));
	return (b, first, nil);
}

crypt(v: ref Vol, b: array of byte, first: big, dir: int)
{
	for(i := 0; i < len b; i += Unit)
		kr->aesxts(v.xts, first + big (i/Unit), b[i:i+Unit], Unit, dir);
}

Vol.read(v: self ref Vol, buf: array of byte, n: int, off: big): int
{
	if(n < 0 || n > len buf || off < big 0){
		sys->werrstr("bad offset or count");
		return -1;
	}
	if(off >= v.hdr.datalen)
		return 0;
	if(big n > v.hdr.datalen - off)
		n = int (v.hdr.datalen - off);
	if(n == 0)
		return 0;
	if(off % big Unit == big 0 && n % Unit == 0){
		# whole units, as a file system reads: deciphered where they are wanted
		if(!readinto(v.fd, v.hdr.dataoff + off, buf, n)){
			sys->werrstr(sprint("%s: reading: %r", v.dev));
			return -1;
		}
		crypt(v, buf[0:n], off / big Unit, Keyring->Decrypt);
		return n;
	}
	(b, first, err) := span(v, n, off);
	if(err != nil){
		sys->werrstr(err);
		return -1;
	}
	crypt(v, b, first, Keyring->Decrypt);
	o := int (off - first * big Unit);
	buf[0:] = b[o:o+n];
	ks->clear(b);
	return n;
}

Vol.write(v: self ref Vol, buf: array of byte, n: int, off: big): int
{
	if(n < 0 || n > len buf || off < big 0){
		sys->werrstr("bad offset or count");
		return -1;
	}
	if(v.rdonly){
		sys->werrstr("volume is read only");
		return -1;
	}
	if(off + big n > v.hdr.datalen){
		sys->werrstr("write past the end of the volume");
		return -1;
	}
	if(n == 0)
		return 0;
	first := off / big Unit;
	o := int (off - first * big Unit);
	b: array of byte;
	if(o == 0 && n % Unit == 0)
		b = array[n] of byte;
	else {
		# units written in part keep the rest of what they held
		err: string;
		(b, nil, err) = span(v, n, off);
		if(err != nil){
			sys->werrstr(err);
			return -1;
		}
		crypt(v, b, first, Keyring->Decrypt);
	}
	b[o:] = buf[0:n];
	crypt(v, b, first, Keyring->Encrypt);
	if(!writeat(v.fd, v.hdr.dataoff + first * big Unit, b)){
		sys->werrstr(sprint("%s: writing: %r", v.dev));
		return -1;
	}
	return n;
}

spec(id: string): string
{
	return "proto=pass service=diskcrypt user=" + id;
}

tell(s: string): string
{
	fd := sys->open(FACTOTUM, Sys->OWRITE);
	if(fd == nil)
		return sprint("no factotum: %r");
	b := array of byte s;
	n := sys->write(fd, b, len b);
	ks->clear(b);
	if(n != len b)
		return sprint("factotum: %r");
	return nil;
}

haskept(id: string): int
{
	return ishex(id, 8) && factotum->haskey(spec(id));
}

kept(id: string): array of byte
{
	# asked whether it has it first: asked for a key it has not, factotum
	# asks the user for a password nobody knows
	if(!ishex(id, 8) || !factotum->haskey(spec(id)))
		return nil;
	(nil, pw) := factotum->getuserpasswd(spec(id));
	d := unhex(pw);
	if(len d != Secret)
		return nil;
	return d;
}

keep(id: string, secret: array of byte): string
{
	if(!ishex(id, 8) || len secret != Secret)
		return "not a volume's secret";
	forget(id);
	return tell("key " + spec(id) + " !password=" + hex(secret));
}

forget(id: string): string
{
	if(!ishex(id, 8) || !factotum->haskey(spec(id)))
		return nil;
	return tell("delkey " + spec(id));
}

# Open dev as how says.  Returns the volume, its secret (the caller's
# to clear), the slot that opened it (nil for the kept key) and an error.
unlock(dev: string, how: ref How): (ref Vol, array of byte, string, string)
{
	(l, err) := headers(dev);
	if(err != nil)
		return (nil, nil, nil, err);
	if(!how.recov && !how.pass && how.slot == nil && !how.nokept){
		secret := kept((hd l).id);
		if(secret != nil){
			(v, e) := open(dev, secret, how.rdonly);
			if(e != nil){
				ks->clear(secret);
				return (nil, nil, nil, e + " (the key kept in factotum; disk/crypt forget drops it)");
			}
			return (v, secret, nil, nil);
		}
	}
	text: string;
	if(how.recov || how.pass){
		text = secretline();
		if(text == nil){
			if(how.pass)
				return (nil, nil, nil, "no password on standard input");
			return (nil, nil, nil, "no recovery key on standard input");
		}
	}
	why := dev + " has no slot for a device (a recovery key is read with -r, a password with -P)";
	if(how.recov)
		why = dev + " has no slot for a recovery key";
	if(how.pass)
		why = dev + " has no slot for a password";
	if(how.slot != nil)
		why = dev + " has no slot " + how.slot;
	pins: list of (string, string);
	wrong := 0;
	for(; l != nil; l = tl l){
		h := hd l;
    Slots:
		for(sl := h.slots; sl != nil; sl = tl sl){
			s := hd sl;
			if(how.slot != nil && s.name != how.slot)
				continue;
			secret: array of byte;
			e: string;
			if(how.recov){
				if(s.kind != "recovery")
					continue;
				(secret, e) = ks->recover(s, h.id, text);
				if(secret == nil && str->splitstrl(e, "not that recovery key").t1 != nil && ++wrong > 1)
					e = "that recovery key opens none of the slots of " + dev;
			}else if(how.pass){
				if(s.kind != "password")
					continue;
				(secret, e) = ks->passopen(s, h.id, text);
				if(secret == nil && str->splitstrl(e, "not that password").t1 != nil && ++wrong > 1)
					e = "that password opens none of the slots of " + dev;
			}else{
				if(s.kind != "device")
					continue;
				pin: string;
				if(s.pin){
					for(p := pins; p != nil; p = tl p)
						if((hd p).t0 == s.dir)
							pin = (hd p).t1;
					if(pin == nil){
						(pin, e) = askpin(s.dir);
						if(e != nil)
							return (nil, nil, nil, e);
						pins = (s.dir, pin) :: pins;
					}
				}
				sys->fprint(sys->fildes(2), "%s: slot %s: waiting for %s\n", dev, s.name, s.dir);
				(secret, e) = ks->open(s, h.id, pin, how.wait*1000);
			}
			if(secret != nil){
				(v, oe) := open(dev, secret, how.rdonly);
				if(oe == nil)
					return (v, secret, s.name, nil);
				ks->clear(secret);
				e = oe;
			}
			why = e;
			# a device allows few wrong PINs before it locks, and the
			# next slot would be given the same one
			if(refusedpin(e))
				break Slots;
		}
	}
	return (nil, nil, nil, why);
}

secretline(): string
{
	b := array[1] of byte;
	line := array[1024] of byte;
	n := 0;
	fd := sys->fildes(0);
	while(n < len line && sys->read(fd, b, 1) == 1 && b[0] != byte '\n')
		line[n++] = b[0];
	if(n > 0 && line[n-1] == byte '\r')
		n--;
	s := string line[0:n];
	ks->clear(line);
	return s;
}

refusedpin(e: string): int
{
	for(l := "PIN_INVALID" :: "PIN_AUTH_INVALID" :: "PIN_BLOCKED" :: "PIN_AUTH_BLOCKED" :: "UV_BLOCKED" :: nil; l != nil; l = tl l)
		if(str->splitstrl(e, hd l).t1 != nil)
			return 1;
	return 0;
}

askpin(dir: string): (string, string)
{
	if(login == nil)
		login = load Login Login->PATH;
	if(login == nil)
		return (nil, sprint("cannot load %s: %r", Login->PATH));
	(b, err) := login->readsecret(sys->fildes(0), "PIN for " + dir + ": ");
	if(err != nil)
		return (nil, err);
	s := string b;
	login->zero(b);
	if(s == nil)
		return (nil, "no PIN given");
	return (s, nil);
}
