implement Ventiring;

#
# The file is text, one record a line, words quoted as sh(1) does:
#
#	ventikeys 2 ringid saved
#	slot ...			(keyslot(2))
#	class name period keep
#	key id class from till until destroyed wrapped
#	hold matter target when
#	mac hmac
#
# Times are seconds since 1970, in as many digits as they take: a key
# kept fifteen years outlasts an int.  A key destroyed has "-" for
# wrapped.  A key is wrapped by AES-256-GCM with its id the associated
# data; the last line is HMAC-SHA-384 of all before it, so that no
# date, hold or record is changed by whoever has the file alone.  Both
# keys are made from the ring's secret by HKDF-SHA-384, salt "infernode
# ventikeys 2", info "wrap" and "mac".  The secret is in factotum:
#
#	proto=pass service=ventikeys user=ringid !password=secret
#
# and in each slot, for when factotum has not got it.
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

Maxring: con 4*1024*1024;
Nonce: con 12;
Tag: con 16;
Secret: con 32;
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

wrapkey(r: ref Ring): array of byte
{
	return ks->hkdf(array of byte "infernode ventikeys 2", r.secret, "wrap", 32);
}

macof(r: ref Ring, text: string): string
{
	return hex(hmac(ks->hkdf(array of byte "infernode ventikeys 2", r.secret, "mac", 48), array of byte text));
}

wrap(r: ref Ring, id: string, k: array of byte): (array of byte, string)
{
	(nonce, err) := rand(Nonce);
	if(err != nil)
		return (nil, err);
	st := kr->aesgcmsetup(wrapkey(r), nonce);
	if(st == nil)
		return (nil, "cannot set up AES-GCM");
	(c, tag) := kr->aesgcmencrypt(st, k, array of byte id);
	if(len c != len k || len tag != Tag)
		return (nil, "AES-GCM encryption failed");
	w := array[Nonce+len c+Tag] of byte;
	w[0:] = nonce;
	w[Nonce:] = c;
	w[Nonce+len c:] = tag;
	return (w, nil);
}

unwrap(r: ref Ring, k: ref Key): (ref Sealkey, string)
{
	w := k.wrapped;
	if(len w != Nonce+Venti->Sealkeysize+Tag)
		return (nil, "key " + k.id + " is damaged");
	st := kr->aesgcmsetup(wrapkey(r), w[0:Nonce]);
	if(st == nil)
		return (nil, "cannot set up AES-GCM");
	d := kr->aesgcmdecrypt(st, w[Nonce:len w-Tag], array of byte k.id, w[len w-Tag:]);
	if(d == nil)
		return (nil, "key " + k.id + " does not unwrap");
	sk := Sealkey.new(d);
	clear(d);
	if(sk == nil || sk.idtext() != k.id)
		return (nil, "key " + k.id + " is not that key");
	return (sk, nil);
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

Ring.addkey(r: self ref Ring, class: string): (ref Key, string)
{
	c: ref Class;
	for(l := r.classes; l != nil; l = tl l)
		if((hd l).name == class)
			c = hd l;
	if(c == nil)
		return (nil, "no class " + class);
	(d, err) := rand(Venti->Sealkeysize);
	if(err != nil)
		return (nil, err);
	id := Sealkey.new(d).idtext();
	w: array of byte;
	(w, err) = wrap(r, id, d);
	clear(d);
	if(err != nil)
		return (nil, err);
	t := now();
	till := t + big c.period*Day;
	k := ref Key(id, class, t, till, till + big c.keep*Day, big 0, w);
	r.keys = append(r.keys, k);
	return (k, nil);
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
	clear(k.wrapped);
	k.wrapped = nil;
	return nil;
}

Ring.sealkeys(r: self ref Ring): (list of ref Sealkey, string)
{
	l: list of ref Sealkey;
	for(kl := r.keys; kl != nil; kl = tl kl){
		k := hd kl;
		if(k.destroyed != big 0){
			l = Sealkey.lost(unhex(k.id), "destroyed on " + date(k.destroyed)) :: l;
			continue;
		}
		(sk, err) := unwrap(r, k);
		if(err != nil)
			return (nil, err);
		l = sk :: l;
	}
	return (l, nil);
}

text(r: ref Ring): string
{
	s := sprint("ventikeys 2 %s %bd\n", r.id, r.saved);
	for(sl := r.slots; sl != nil; sl = tl sl)
		s += (hd sl).text() + "\n";
	for(cl := r.classes; cl != nil; cl = tl cl)
		s += sprint("class %s %d %d\n", str->quoted((hd cl).name :: nil), (hd cl).period, (hd cl).keep);
	for(kl := r.keys; kl != nil; kl = tl kl){
		k := hd kl;
		w := "-";
		if(k.wrapped != nil)
			w = hex(k.wrapped);
		s += sprint("key %s %s %bd %bd %bd %bd %s\n", k.id, str->quoted(k.class :: nil),
			k.from, k.till, k.until, k.destroyed, w);
	}
	for(hl := r.holds; hl != nil; hl = tl hl)
		s += sprint("hold %s %bd\n", str->quoted((hd hl).matter :: (hd hl).target :: nil), (hd hl).when);
	return s;
}

# The ring a file's text is, its mac checked under secret; the secret is
# asked of factotum when it is nil.
parse(path, s: string, secret: array of byte): (ref Ring, string)
{
	bad := path + ": not a ring of venti keys";
	# the mac line is the last, and covers every byte before it
	i := len s - 1;
	if(i < 0 || s[i] != '\n')
		return (nil, bad + ", or cut short");
	for(i--; i >= 0 && s[i] != '\n'; i--)
		;
	body := s[0:i+1];
	last := str->unquoted(s[i+1:len s-1]);
	(nil, lines) := sys->tokenize(body, "\n");
	if(len last != 2 || hd last != "mac" || lines == nil)
		return (nil, bad + ", or cut short");
	h := str->unquoted(hd lines);
	if(len h != 4 || hd h != "ventikeys" || hd tl h != "2")
		return (nil, bad);
	h = tl tl h;
	r := ref Ring(path, hd h, secret, number(hd tl h), nil, nil, nil, nil, nil);
	if(len r.id != 16 || unhex(r.id) == nil || r.saved < big 0)
		return (nil, bad);
	if(r.secret == nil){
		err: string;
		(r.secret, err) = getsecret(r.id);
		if(err != nil)
			return (nil, path + ": " + err);
	}
	if(!samestr(macof(r, body), hd tl last))
		return (nil, path + ": changed by something that has not its secret, or its secret is another's");
	for(lines = tl lines; lines != nil; lines = tl lines){
		if(len hd lines > 5 && (hd lines)[0:5] == "slot "){
			sl := Slot.parse(hd lines);
			if(sl == nil)
				return (nil, bad);
			r.slots = sl :: r.slots;
			continue;
		}
		f := array[8] of string;
		n := 0;
		for(l := str->unquoted(hd lines); l != nil; l = tl l){
			if(n == len f)
				return (nil, bad);
			f[n++] = hd l;
		}
		if(n == 4 && f[0] == "class")
			r.classes = ref Class(f[1], int f[2], int f[3]) :: r.classes;
		else if(n == 8 && f[0] == "key"){
			k := ref Key(f[1], f[2], number(f[3]), number(f[4]), number(f[5]), number(f[6]), nil);
			if(f[7] != "-")
				k.wrapped = unhex(f[7]);
			if(len unhex(k.id) != Venti->Sealidsize || k.from < big 0 || k.till < big 0 || k.until < big 0 || k.destroyed < big 0 ||
			   (k.wrapped == nil) != (k.destroyed != big 0))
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
	(nil, lines) := sys->tokenize(s, "\n");
	h: list of string;
	if(lines != nil)
		h = str->unquoted(hd lines);
	if(len h != 4 || hd h != "ventikeys" || hd tl h != "2")
		return (nil, nil, path + ": not a ring of venti keys");
	l: list of ref Slot;
	for(lines = tl lines; lines != nil; lines = tl lines)
		if((sl := Slot.parse(hd lines)) != nil)
			l = sl :: l;
	return (hd tl tl h, backwards(l), nil);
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

spec(id: string): string
{
	return "proto=pass service=ventikeys user=" + id;
}

getsecret(id: string): (array of byte, string)
{
	# asked whether it has it first: asking for a key it has not would
	# have it ask the user for a password nobody knows
	if(!factotum->haskey(spec(id)))
		return (nil, "factotum has no secret for this ring (" + spec(id) + "): unlock it, or ventikeys unlock, or ventikeys recover");
	(nil, pw) := factotum->getuserpasswd(spec(id));
	d := unhex(pw);
	if(len d != Secret)
		return (nil, "factotum's secret for this ring is not one");
	return (d, nil);
}

givesecret(id: string, secret: array of byte): string
{
	fd := sys->open(FACTOTUM, Sys->OWRITE);
	if(fd == nil)
		return sprint("no factotum to keep the ring's secret: %r");
	b := array of byte ("key " + spec(id) + " !password=" + hex(secret));
	n := sys->write(fd, b, len b);
	clear(b);
	if(n != len b)
		return sprint("factotum did not take the ring's secret: %r");
	return nil;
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

open(path: string): (ref Ring, string)
{
	(s, err) := readfile(path);
	if(err != nil)
		return (nil, err);
	return parse(path, s, nil);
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
	s := text(r);
	d := array of byte (s + "mac " + macof(r, s) + "\n");
	# a wstat that changes nothing has the host write the file out
	if(sys->write(r.lock, d, len d) != len d || sys->fwstat(r.lock, sys->nulldir) < 0){
		err := sprint("%s.new: %r", r.path);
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
	return nil;
}

create(path: string): (ref Ring, list of string, string)
{
	(ok, nil) := sys->stat(path);
	if(ok >= 0)
		return (nil, nil, path + ": there already");
	(fd, err) := takelock(path);
	if(err != nil)
		return (nil, nil, err);
	r := ref Ring(path, nil, nil, big 0, nil, nil, nil, nil, fd);
	texts: list of string;
	b: array of byte;
	(b, err) = rand(8+Secret);
	if(err == nil){
		r.id = hex(b[0:8]);
		r.secret = array[Secret] of byte;
		r.secret[0:] = b[8:];
		# two, as one that is lost must not lose the ring
		for(i := Keyslot->Least; i > 0 && err == nil; i--){
			s: ref Slot;
			t: string;
			(s, t, err) = ks->recovery(r.id, "recovery" + string i, r.secret);
			r.slots = s :: r.slots;
			texts = t :: texts;
		}
	}
	if(err == nil)
		err = givesecret(r.id, r.secret);
	if(err != nil){
		r.abandon();
		return (nil, nil, err);
	}
	err = r.commit();
	if(err != nil)
		return (nil, nil, err);
	return (r, texts, nil);
}

unlock(path: string, secret: array of byte): string
{
	(txt, err) := readfile(path);
	if(err != nil)
		return err;
	r: ref Ring;
	(r, err) = parse(path, txt, secret);
	if(err != nil)
		return err;
	return givesecret(r.id, r.secret);
}

# the key a class is written with now, if there is one
current(r: ref Ring, class: string): ref Key
{
	t := now();
	c: ref Key;
	for(l := r.keys; l != nil; l = tl l){
		k := hd l;
		if(k.class == class && k.destroyed == big 0 && k.from <= t+Day && t < k.till)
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
			(k, err) = r.addkey(class);
			if(err != nil){
				r.abandon();
				return (nil, path + ": " + err);
			}
			# kept before anything is written under it
			if((err = r.commit()) != nil)
				return (nil, err);
		}
	}
	return unwrap(r, k);
}

readkeys(path: string): (list of ref Sealkey, string)
{
	(r, err) := open(path);
	if(err != nil)
		return (nil, err);
	return r.sealkeys();
}
