implement Ventiring;

#
# The file is text, one record a line, words quoted as sh(1) does:
#
#	ventikeys 3 ringid gen saved
#	public pk			(ML-KEM-1024)
#	private wrapped			(its private key, under the person's secret)
#	machine gen sealed		(the machine's secret, to pk)
#	slot ...			(keyslot(2): the person's secret)
#	class name period keep
#	key id class from till until destroyed sealed local
#	hold matter target when
#	mac hmac
#
# Times are seconds since 1970, in as many digits as they take: a key
# kept fifteen years outlasts an int.  "-" is for what is not there.
#
# There are two secrets.  The person's is in no file and not in factotum
# but while the ring is unlocked: each slot gives it, and it opens the
# private key, and so every key not destroyed.  The machine's is in
# factotum, saved with its other keys, and opens the keys of the current
# periods (local); and by the public key the machine can seal a new one with
# nobody there.  So whoever has the machine reads what it is archiving
# now, and not what it archived before.
#
# When a period ends, or a key is destroyed, its local form goes, and the
# machine has a new secret (gen counts them), so that the one it has
# opens nothing in an older copy of this file.
#
# local and private are AES-256-GCM under a key made by HKDF-SHA-384,
# salt "infernode ventikeys 3", from the machine's secret (info "wrap") and
# the person's ("private"); the last line is HMAC-SHA-384 of all before it
# under the machine's (info "mac"), so that no date, hold or record is changed
# by whoever has the file alone.  In factotum:
#
#	proto=pass service=ventikeys user=ringid gen=n !password=secret
#	proto=pass service=ventikeys-unlock user=ringid save=no tag=t !password=secret
#
# A change is written whole to file.new, made for exclusive use (so it
# is the lock too), and renamed over the file.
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
include "daytime.m";
	daytime: Daytime;
include "factotum.m";
	factotum: Factotum;
include "venti.m";
	venti: Venti;
	Sealkey: import venti;
include "keyslot.m";
	ks: Keyslot;
	Slot: import ks;
include "ventiring.m";

Maxring: con 32*1024*1024;
Nonce: con 12;
Tag: con 16;
Secret: con 32;
Salt: con "infernode ventikeys 3";
Sealed: con Keyring->MLKEM1024_CTLEN+Venti->Sealkeysize+Tag;
FACTOTUM: con "/mnt/factotum/ctl";

init(): string
{
	if(sys != nil && venti != nil)
		return nil;
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	random = load Random Random->PATH;
	str = load String String->PATH;
	daytime = load Daytime Daytime->PATH;
	factotum = load Factotum Factotum->PATH;
	if(kr == nil || random == nil || str == nil || daytime == nil || factotum == nil)
		return sprint("ventiring: cannot load a module: %r");
	factotum->init();
	ks = load Keyslot Keyslot->PATH;
	if(ks == nil)
		return sprint("ventiring: cannot load %s: %r", Keyslot->PATH);
	if((err := ks->init()) != nil)
		return err;
	v := load Venti Venti->PATH;
	if(v == nil)
		return sprint("ventiring: cannot load %s: %r", Venti->PATH);
	v->init();
	venti = v;
	return nil;
}

defpath(): string
{
	fd := sys->open("/env/ventikeys", Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[1024] of byte;
	n := sys->read(fd, b, len b);
	while(n > 0 && (b[n-1] == byte 0 || b[n-1] == byte '\n'))
		n--;
	if(n <= 0)
		return nil;
	return string b[0:n];
}

now(): big
{
	return big daytime->now();
}

# Days to a date by the calendar's own arithmetic: daytime(2) has times
# as ints, and keys are kept past 2038.
date(t: big): string
{
	z := t/Day + big 719468;
	era := z/big 146097;
	doe := int (z - era*big 146097);
	yoe := (doe - doe/1460 + doe/36524 - doe/146096)/365;
	doy := doe - (365*yoe + yoe/4 - yoe/100);
	mp := (5*doy + 2)/153;
	m := mp + 3;
	y := yoe + int era*400;
	if(m > 12){
		m -= 12;
		y++;
	}
	return sprint("%.4d-%.2d-%.2d", y, m, doy - (153*mp + 2)/5 + 1);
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

number(s: string): big
{
	if(s == nil || len s > 15)
		return big -1;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return big -1;
	return big s;
}

hmac(key, d: array of byte): array of byte
{
	digest := array[Keyring->SHA384dlen] of byte;
	kr->hmac_sha384(d, len d, key, digest, nil);
	return digest;
}

sub(secret: array of byte, info: string, n: int): array of byte
{
	return ks->hkdf(array of byte Salt, secret, info, n);
}

macof(r: ref Ring, text: string): string
{
	return hex(hmac(sub(r.machine, "mac", 48), array of byte text));
}

wrap(key: array of byte, what: string, k: array of byte): (string, string)
{
	(nonce, err) := rand(Nonce);
	if(err != nil)
		return (nil, err);
	st := kr->aesgcmsetup(key, nonce);
	if(st == nil)
		return (nil, "cannot set up AES-GCM");
	(c, tag) := kr->aesgcmencrypt(st, k, array of byte what);
	if(len c != len k || len tag != Tag)
		return (nil, "AES-GCM encryption failed");
	return (hex(nonce) + hex(c) + hex(tag), nil);
}

unwrap(key: array of byte, what, s: string): array of byte
{
	w := unhex(s);
	if(len w < Nonce+Tag)
		return nil;
	st := kr->aesgcmsetup(key, w[0:Nonce]);
	if(st == nil)
		return nil;
	return kr->aesgcmdecrypt(st, w[Nonce:len w-Tag], array of byte what, w[len w-Tag:]);
}

# what a key is sealed as
keywhat(r: ref Ring, id: string): string
{
	return "ventikeys " + r.id + " key " + id;
}

machinewhat(r: ref Ring): string
{
	return sprint("ventikeys %s machine %d", r.id, r.gen);
}

thekey(k: ref Key, d: array of byte): (ref Sealkey, string)
{
	if(d == nil)
		return (nil, "key " + k.id + " does not unwrap");
	sk := Sealkey.new(d);
	clear(d);
	if(sk == nil || sk.idtext() != k.id)
		return (nil, "key " + k.id + " is not that key");
	return (sk, nil);
}

localkey(r: ref Ring, k: ref Key): (ref Sealkey, string)
{
	return thekey(k, unwrap(sub(r.machine, "wrap", 32), k.id, k.local));
}

# The private key, which has the public one in it (FIPS 203, 7.1): one put
# in the ring by whoever had the machine is seen here.
privkey(r: ref Ring, secret: array of byte): (array of byte, string)
{
	sk := unwrap(sub(secret, "private", 32), "ventikeys " + r.id + " private", r.private);
	if(sk == nil)
		return (nil, "the ring's private key does not open");
	at := Keyring->MLKEM1024_SKLEN - Keyring->MLKEM1024_PKLEN - 64;
	if(len sk != Keyring->MLKEM1024_SKLEN || !same(sk[at:at+Keyring->MLKEM1024_PKLEN], r.pk)){
		clear(sk);
		return (nil, "the ring's public key is not its private key's: it was changed, and what was archived since is sealed to somebody else");
	}
	return (sk, nil);
}

same(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	v := 0;
	for(i := 0; i < len a; i++)
		v |= int (a[i]^b[i]);
	return v == 0;
}

clear(d: array of byte)
{
	for(i := 0; i < len d; i++)
		d[i] = byte 0;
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

Ring.held(r: self ref Ring, k: ref Key): list of string
{
	l: list of string;
	for(h := r.holds; h != nil; h = tl h)
		if((hd h).target == k.class || (hd h).target == k.id)
			l = (hd h).matter :: l;
	return l;
}

Ring.addkey(r: self ref Ring, class: string): (ref Key, ref Sealkey, string)
{
	c: ref Class;
	for(l := r.classes; l != nil; l = tl l)
		if((hd l).name == class)
			c = hd l;
	if(c == nil)
		return (nil, nil, "no class " + class);
	(d, err) := rand(Venti->Sealkeysize);
	if(err != nil)
		return (nil, nil, err);
	sk := Sealkey.new(d);
	id := sk.idtext();
	sealed: array of byte;
	local: string;
	(sealed, err) = ks->seal(r.pk, keywhat(r, id), d);
	if(err == nil && c.period > 0)
		(local, err) = wrap(sub(r.machine, "wrap", 32), id, d);
	clear(d);
	if(err != nil)
		return (nil, nil, err);
	t := now();
	till := t + big c.period*Day;
	k := ref Key(id, class, t, till, till + big c.keep*Day, big 0, hex(sealed), local);
	r.keys = append(r.keys, k);
	return (k, sk, nil);
}

append(l: list of ref Key, k: ref Key): list of ref Key
{
	if(l == nil)
		return k :: nil;
	return hd l :: append(tl l, k);
}

Ring.destroy(r: self ref Ring, k: ref Key): string
{
	if(k.destroyed != big 0)
		return "key " + k.id + " is destroyed already";
	if((l := r.held(k)) != nil){
		s := "";
		for(; l != nil; l = tl l)
			s += " " + str->quoted(hd l :: nil);
		return "key " + k.id + " is held for" + s;
	}
	k.destroyed = now();
	k.sealed = nil;
	if(k.local != nil)
		r.dropped = 1;
	k.local = nil;
	return nil;
}

Ring.sealkeys(r: self ref Ring): (list of ref Sealkey, string)
{
	priv: array of byte;
	if(r.secret != nil){
		err: string;
		(priv, err) = privkey(r, r.secret);
		if(err != nil)
			return (nil, err);
	}
	l: list of ref Sealkey;
	for(kl := r.keys; kl != nil; kl = tl kl){
		k := hd kl;
		sk: ref Sealkey;
		err: string;
		if(k.destroyed != big 0)
			sk = Sealkey.lost(unhex(k.id), "destroyed on " + date(k.destroyed));
		else if(k.local != nil)
			(sk, err) = localkey(r, k);
		else if(priv != nil){
			d: array of byte;
			(d, err) = ks->unseal(priv, keywhat(r, k.id), unhex(k.sealed));
			if(err == nil)
				(sk, err) = thekey(k, d);
		}else
			sk = Sealkey.lost(unhex(k.id), "which this machine has not kept: ventikeys unlock");
		if(err != nil){
			clear(priv);
			return (nil, err);
		}
		l = sk :: l;
	}
	clear(priv);
	return (l, nil);
}

dash(s: string): string
{
	if(s == nil)
		return "-";
	return s;
}

text(r: ref Ring): string
{
	s := sprint("ventikeys 3 %s %d %bd\npublic %s\nprivate %s\nmachine %s\n", r.id, r.gen, r.saved,
		hex(r.pk), r.private, r.sealedm);
	for(sl := r.slots; sl != nil; sl = tl sl)
		s += (hd sl).text() + "\n";
	for(cl := r.classes; cl != nil; cl = tl cl)
		s += sprint("class %s %d %d\n", str->quoted((hd cl).name :: nil), (hd cl).period, (hd cl).keep);
	for(kl := r.keys; kl != nil; kl = tl kl){
		k := hd kl;
		s += sprint("key %s %s %bd %bd %bd %bd %s %s\n", k.id, str->quoted(k.class :: nil),
			k.from, k.till, k.until, k.destroyed, dash(k.sealed), dash(k.local));
	}
	for(hl := r.holds; hl != nil; hl = tl hl)
		s += sprint("hold %s %bd\n", str->quoted((hd hl).matter :: (hd hl).target :: nil), (hd hl).when);
	return s;
}

ishex(s: string, n: int): int
{
	if(len s != 2*n)
		return 0;
	for(i := 0; i < len s; i++)
		if(!(s[i] >= '0' && s[i] <= '9' || s[i] >= 'a' && s[i] <= 'f'))
			return 0;
	return 1;
}

BAD: con ": not a ring of venti keys";

# the first lines, which are not checked yet
header(path, s: string): (ref Ring, list of string, string)
{
	bad := path + BAD;
	(nil, lines) := sys->tokenize(s, "\n");
	if(len lines < 5)
		return (nil, nil, bad + ", or cut short");
	h := str->unquoted(hd lines);
	if(len h != 5 || hd h != "ventikeys")
		return (nil, nil, bad);
	if(hd tl h != "3")
		return (nil, nil, bad + " of this form (" + hd tl h + "; this is 3)");
	h = tl tl h;
	gen := number(hd tl h);
	r := ref Ring;
	r.path = path;
	r.id = hd h;
	r.gen = int gen;
	r.saved = number(hd tl tl h);
	if(!ishex(r.id, 8) || gen < big 1 || gen > big 16r7ffffffe || r.saved < big 0)
		return (nil, nil, bad);
	lines = tl lines;
	want := "public" :: "private" :: "machine" :: nil;
	got := array[3] of string;
	for(i := 0; i < 3; i++){
		(n, f) := sys->tokenize(hd lines, " ");
		if(n != 2 || hd f != hd want)
			return (nil, nil, bad);
		got[i] = hd tl f;
		lines = tl lines;
		want = tl want;
	}
	if(!ishex(got[0], Keyring->MLKEM1024_PKLEN) ||
	   !ishex(got[1], Nonce+Keyring->MLKEM1024_SKLEN+Tag) ||
	   !ishex(got[2], Keyring->MLKEM1024_CTLEN+Secret+Tag))
		return (nil, nil, bad);
	r.pk = unhex(got[0]);
	r.private = got[1];
	r.sealedm = got[2];
	return (r, lines, nil);
}

# The ring a file's text is, its mac checked under the machine's secret,
# which is asked of factotum when it is nil.
parse(path, s: string, machine: array of byte): (ref Ring, string)
{
	bad := path + BAD;
	# the mac line is the last, and covers every byte before it
	i := len s - 1;
	if(i < 0 || s[i] != '\n')
		return (nil, bad + ", or cut short");
	for(i--; i >= 0 && s[i] != '\n'; i--)
		;
	body := s[0:i+1];
	last := str->unquoted(s[i+1:len s-1]);
	(r, lines, err) := header(path, body);
	if(err != nil)
		return (nil, err);
	if(len last != 2 || hd last != "mac")
		return (nil, bad + ", or cut short");
	r.machine = machine;
	if(r.machine == nil){
		(r.machine, err) = getmachine(r.id, r.gen);
		if(err != nil)
			return (nil, path + ": " + err);
	}
	if(!samestr(macof(r, body), hd tl last))
		return (nil, path + ": changed by something that has not its secret, or its secret is another's");
	r.secret = getheld(r.id);
	for(; lines != nil; lines = tl lines){
		if(len hd lines > 5 && (hd lines)[0:5] == "slot "){
			sl := Slot.parse(hd lines);
			if(sl == nil)
				return (nil, bad);
			r.slots = sl :: r.slots;
			continue;
		}
		f := array[9] of string;
		n := 0;
		for(l := str->unquoted(hd lines); l != nil; l = tl l){
			if(n == len f)
				return (nil, bad);
			f[n++] = hd l;
		}
		if(n == 4 && f[0] == "class")
			r.classes = ref Class(f[1], int f[2], int f[3]) :: r.classes;
		else if(n == 9 && f[0] == "key"){
			k := ref Key(f[1], f[2], number(f[3]), number(f[4]), number(f[5]), number(f[6]), nil, nil);
			if(f[7] != "-")
				k.sealed = f[7];
			if(f[8] != "-")
				k.local = f[8];
			if(!ishex(k.id, Venti->Sealidsize) || k.from < big 0 || k.till < big 0 || k.until < big 0 || k.destroyed < big 0 ||
			   (k.sealed == nil) != (k.destroyed != big 0) || k.sealed != nil && !ishex(k.sealed, Sealed) ||
			   k.local != nil && (k.destroyed != big 0 || !ishex(k.local, Nonce+Venti->Sealkeysize+Tag)))
				return (nil, bad);
			r.keys = k :: r.keys;
		}else if(n == 4 && f[0] == "hold")
			r.holds = ref Hold(f[1], f[2], number(f[3])) :: r.holds;
		else
			return (nil, bad);
	}
	r.slots = backwards(r.slots);
	cl: list of ref Class;
	for(; r.classes != nil; r.classes = tl r.classes)
		cl = hd r.classes :: cl;
	r.classes = cl;
	kl: list of ref Key;
	for(; r.keys != nil; r.keys = tl r.keys)
		kl = hd r.keys :: kl;
	r.keys = kl;
	hl: list of ref Hold;
	for(; r.holds != nil; r.holds = tl r.holds)
		hl = hd r.holds :: hl;
	r.holds = hl;
	return (r, nil);
}

backwards(l: list of ref Slot): list of ref Slot
{
	r: list of ref Slot;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

slots(path: string): (string, list of ref Slot, string)
{
	(s, err) := readfile(path);
	if(err != nil)
		return (nil, nil, err);
	r: ref Ring;
	lines: list of string;
	(r, lines, err) = header(path, s);
	if(err != nil)
		return (nil, nil, err);
	l: list of ref Slot;
	for(; lines != nil; lines = tl lines)
		if((sl := Slot.parse(hd lines)) != nil)
			l = sl :: l;
	return (r.id, backwards(l), nil);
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

spec(id: string, gen: int): string
{
	return sprint("proto=pass service=ventikeys user=%s gen=%d", id, gen);
}

heldspec(id: string): string
{
	return "proto=pass service=ventikeys-unlock user=" + id;
}

getmachine(id: string, gen: int): (array of byte, string)
{
	# asked whether it has it first: asking for a key it has not would
	# have it ask the user for a password nobody knows
	if(!factotum->haskey(spec(id, gen)))
		return (nil, "factotum has not this machine's secret for the ring (" + spec(id, gen) + "): unlock factotum, or ventikeys unlock, or ventikeys recover");
	(nil, pw) := factotum->getuserpasswd(spec(id, gen));
	d := unhex(pw);
	if(len d != Secret)
		return (nil, "factotum's secret for this ring is not one");
	return (d, nil);
}

getheld(id: string): array of byte
{
	if(!factotum->haskey(heldspec(id)))
		return nil;
	(nil, pw) := factotum->getuserpasswd(heldspec(id));
	d := unhex(pw);
	if(len d != Secret)
		return nil;
	return d;
}

tell(s: string): string
{
	fd := sys->open(FACTOTUM, Sys->OWRITE);
	if(fd == nil)
		return sprint("no factotum to keep the ring's secret: %r");
	b := array of byte s;
	n := sys->write(fd, b, len b);
	clear(b);
	if(n != len b)
		return sprint("factotum: %r");
	return nil;
}

# The machine's secret, given to factotum and saved there now if it saves:
# the file is written next, and needs it.  One of the same gen may be left
# from a change that stopped before its file was in place.
givemachine(r: ref Ring): string
{
	if(factotum->haskey(spec(r.id, r.gen)))
		tell("delkey " + spec(r.id, r.gen));
	err := tell("key " + spec(r.id, r.gen) + " !password=" + hex(r.machine));
	if(err != nil)
		return err;
	if((why := tell("sync")) != nil && saves())
		sys->fprint(sys->fildes(2), "ventikeys: the ring's new secret is in factotum and not yet saved: %s\n", why);
	return nil;
}

# whether factotum has somewhere to save
saves(): int
{
	fd := sys->open("/mnt/factotum/secstore", Sys->OREAD);
	b := array[64] of byte;
	n := 0;
	if(fd != nil)
		n = sys->read(fd, b, len b);
	return n > 0 && string b[0:n] != "none\n";
}

hold(r: ref Ring, tag: string): string
{
	lock(r.id, nil);
	return tell("key " + heldspec(r.id) + " save=no tag=" + tag + " !password=" + hex(r.secret));
}

lock(id, tag: string)
{
	s := heldspec(id);
	if(tag != nil)
		s += " tag=" + tag;
	if(factotum->haskey(s))
		tell("delkey " + s);
}

readfile(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sprint("%s: %r", path));
	d := array[8192] of byte;
	n := 0;
	for(;;){
		if(n == len d){
			if(n >= Maxring)
				return (nil, path + ": too large to be a ring of venti keys");
			nd := array[2*n] of byte;
			nd[0:] = d;
			d = nd;
		}
		m := sys->read(fd, d[n:], len d-n);
		if(m < 0)
			return (nil, sprint("%s: %r", path));
		if(m == 0)
			break;
		n += m;
	}
	return (string d[0:n], nil);
}

# Read again if it was changed meanwhile: its old secret goes with it.
open(path: string): (ref Ring, string)
{
	(s, err) := readfile(path);
	for(tries := 0;; tries++){
		if(err != nil)
			return (nil, err);
		r: ref Ring;
		(r, err) = parse(path, s, nil);
		if(err == nil || tries == 5)
			return (r, err);
		(t, e) := readfile(path);
		if(e != nil || t == s)
			return (nil, err);
		(s, err) = (t, nil);
	}
}

takelock(path: string): (ref Sys->FD, string)
{
	fd := sys->create(path + ".new", Sys->OWRITE|Sys->OEXCL, 8r600);
	if(fd == nil)
		return (nil, sprint("%s.new: %r (another program is changing the ring; if none is, one was stopped part way: remove it)", path));
	return (fd, nil);
}

change(path: string): (ref Ring, string)
{
	(fd, err) := takelock(path);
	if(err != nil)
		return (nil, err);
	r: ref Ring;
	(r, err) = open(path);
	if(err == nil && now() + Day < r.saved)
		err = "the clock says " + date(now()) + " and the ring was last changed on " + date(r.saved) + ": set the clock";
	if(err != nil){
		fd = nil;
		sys->remove(path + ".new");
		return (nil, err);
	}
	r.lock = fd;
	return (r, nil);
}

Ring.abandon(r: self ref Ring)
{
	if(r.lock != nil){
		r.lock = nil;
		sys->remove(r.path + ".new");
	}
}

Ring.commit(r: self ref Ring): string
{
	if(r.lock == nil)
		return "ring not open to change";
	r.saved = now();
	old := r.gen;
	if((rerr := renew(r)) != nil){
		if(r.gen != old)
			tell("delkey " + spec(r.id, r.gen));
		r.abandon();
		return rerr;
	}
	s := text(r);
	d := array of byte (s + "mac " + macof(r, s) + "\n");
	# a wstat that changes nothing has the host write the file out
	if(sys->write(r.lock, d, len d) != len d || sys->fwstat(r.lock, sys->nulldir) < 0){
		err := sprint("%s.new: %r", r.path);
		if(r.gen != old)
			tell("delkey " + spec(r.id, r.gen));
		r.abandon();
		return err;
	}
	r.lock = nil;
	(nil, name) := str->splitstrr(r.path, "/");
	nd := sys->nulldir;
	nd.name = name;
	if(sys->wstat(r.path + ".new", nd) < 0){
		# a file server that will not rename over a file
		sys->remove(r.path);
		if(sys->wstat(r.path + ".new", nd) < 0)
			return sprint("the ring is in %s.new, whole, and could not be renamed: %r", r.path);
	}
	if(r.gen != old && old > 0)
		tell("delkey " + spec(r.id, old));
	return nil;
}

# The local form of a key goes when it is not the one its class is written
# with now, and the machine's secret with it.
renew(r: ref Ring): string
{
	gone := r.gen == 0;
	for(l := r.keys; l != nil; l = tl l){
		k := hd l;
		if(k.local != nil && k != current(r, k.class)){
			k.local = nil;
			gone = 1;
		}
	}
	if(!gone && !r.dropped)
		return nil;
	(m, err) := rand(Secret);
	if(err != nil)
		return err;
	for(l = r.keys; l != nil; l = tl l){
		k := hd l;
		if(k.local == nil)
			continue;
		d := unwrap(sub(r.machine, "wrap", 32), k.id, k.local);
		if(d == nil)
			return "key " + k.id + " does not unwrap";
		(k.local, err) = wrap(sub(m, "wrap", 32), k.id, d);
		clear(d);
		if(err != nil)
			return err;
	}
	r.machine = m;
	r.gen++;
	sealed: array of byte;
	(sealed, err) = ks->seal(r.pk, machinewhat(r), m);
	if(err != nil)
		return err;
	r.sealedm = hex(sealed);
	return givemachine(r);
}

create(path: string): (ref Ring, list of string, string)
{
	(ok, nil) := sys->stat(path);
	if(ok >= 0)
		return (nil, nil, path + ": there already");
	(fd, err) := takelock(path);
	if(err != nil)
		return (nil, nil, err);
	r := ref Ring;
	r.path = path;
	r.lock = fd;
	texts: list of string;
	b: array of byte;
	(b, err) = rand(8+Secret);
	if(err == nil){
		r.id = hex(b[0:8]);
		r.secret = array[Secret] of byte;
		r.secret[0:] = b[8:];
		clear(b);
		sk: array of byte;
		(r.pk, sk) = kr->mlkem1024_keygen();
		(r.private, err) = wrap(sub(r.secret, "private", 32), "ventikeys " + r.id + " private", sk);
		clear(sk);
		# two slots, as one that is lost must not lose the ring
		for(i := Keyslot->Least; i > 0 && err == nil; i--){
			s: ref Slot;
			t: string;
			(s, t, err) = ks->recovery(r.id, "recovery" + string i, r.secret);
			r.slots = s :: r.slots;
			texts = t :: texts;
		}
	}
	if(err != nil){
		r.abandon();
		return (nil, nil, err);
	}
	err = r.commit();
	if(err != nil)
		return (nil, nil, err);
	return (r, texts, nil);
}

unlock(path: string, secret: array of byte, tag: string): string
{
	(txt, err) := readfile(path);
	if(err != nil)
		return err;
	(r, nil, herr) := header(path, txt);
	if(herr != nil)
		return herr;
	(sk, perr) := privkey(r, secret);
	if(perr != nil)
		return path + ": " + perr;
	m: array of byte;
	(m, err) = ks->unseal(sk, machinewhat(r), unhex(r.sealedm));
	clear(sk);
	if(err != nil)
		return path + ": " + err;
	(r, err) = parse(path, txt, m);
	if(err != nil)
		return err;
	if((err = givemachine(r)) != nil)
		return err;
	r.secret = secret;
	return hold(r, tag);
}

# the key a class is written with now, if there is one
current(r: ref Ring, class: string): ref Key
{
	t := now();
	c: ref Key;
	for(l := r.keys; l != nil; l = tl l){
		k := hd l;
		if(k.class == class && k.local != nil && k.from <= t+Day && t < k.till)
			c = k;
	}
	return c;
}

writekey(path, class: string): (ref Sealkey, string)
{
	(r, err) := open(path);
	if(err != nil)
		return (nil, err);
	k := current(r, class);
	if(k == nil){
		(r, err) = change(path);
		if(err != nil)
			return (nil, err);
		# another program may have made it meanwhile
		if((k = current(r, class)) != nil)
			r.abandon();
		else {
			sk: ref Sealkey;
			(k, sk, err) = r.addkey(class);
			if(err != nil){
				r.abandon();
				return (nil, path + ": " + err);
			}
			# kept before anything is written under it
			if((err = r.commit()) != nil)
				return (nil, err);
			return (sk, nil);
		}
	}
	return localkey(r, k);
}

readkeys(path: string): (list of ref Sealkey, string)
{
	(r, err) := open(path);
	if(err != nil)
		return (nil, err);
	return r.sealkeys();
}
