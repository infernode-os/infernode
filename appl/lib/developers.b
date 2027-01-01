implement Developers;

include "sys.m";
	sys: Sys;
include "draw.m";
include "dial.m";
include "keyring.m";
	kr: Keyring;
include "secstore.m";
	secstore: Secstore;
include "twofaslot.m";
	twofaslot: Twofaslot;
include "developers.m";

Signers:	con "#Σ/signerkey";
Ctl:	con "#Σ/signerctl";

init()
{
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	secstore = load Secstore Secstore->PATH;
	if(secstore != nil)
		secstore->init();
	twofaslot = load Twofaslot Twofaslot->PATH;
	if(twofaslot != nil)
		twofaslot->init();
}

parse(text: string): (string, string, string, string)
{
	pk := kr->strtopk(text);
	if(pk == nil)
		return (nil, nil, nil, "that is not a public key");
	t := kr->pktostr(pk);
	(n, l) := sys->tokenize(t, "\n");
	if(n < 3 || hd l != "mldsa87")
		return (nil, nil, nil, "that is not an ML-DSA-87 key, the only kind a program can be signed with");
	who := pk.owner;
	if(who == "" || len who > 64)
		return (nil, nil, nil, "the key has no name, or one too long");
	for(i := 0; i < len who; i++){
		c := who[i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '.'))
			return (nil, nil, nil, "the key's name has a character that is not a letter, a digit, - _ or .");
	}
	line := "";
	for(i = 0; i < len t; i++)
		if(t[i] == '\n')
			line[len line] = '@';
		else
			line[len line] = t[i];
	return (line, who, hash(t), nil);
}

text(line: string): string
{
	t := "";
	for(i := 0; i < len line; i++)
		if(line[i] == '@')
			t[len t] = '\n';
		else
			t[len t] = line[i];
	return t;
}

hash(t: string): string
{
	b := array of byte t;
	d := array[Keyring->SHA384dlen] of byte;
	kr->sha384(b, len b, d, nil);
	s := "";
	for(i := 0; i < len d; i++)
		s += sys->sprint("%.2x", int d[i]);
	return s;
}

change(dir, addr, user, pass, pin, add, remove: string): string
{
	if(secstore == nil)
		return "secstore cannot be loaded";
	who, sum, err: string;
	if(add != nil){
		(nil, who, sum, err) = parse(text(add));
		if(err == nil)
			err = taken(dir, who, sum);
		if(err != nil)
			return err;
	}
	c := secstore->mkcreds(user, pass);
	if(c == nil)
		return "the password could not be checked";
	{
		err = change1(dir, addr, user, pin, c, add, who, sum, remove);
	} exception e {
	"*" =>
		err = "it could not be done: " + e;
	}
	secstore->erasecreds(c);
	return err;
}

change1(dir, addr, user, pin: string, c: ref Secstore->Creds, add, who, sum, remove: string): string
{
	(conn, srv, diag) := secstore->connect6(addr, c);
	if(conn == nil || srv == nil){
		if(diag != nil)
			diag = " (" + diag + ")";
		return "the password was not accepted" + diag;
	}
	root := c.root6;
	if(twofaslot != nil && twofaslot->is2fa(user)){
		(dk, e) := twofaslot->unlock(user, c, "", pin);
		if(dk == nil){
			secstore->bye(conn);
			return "the YubiKey was not accepted: " + e;
		}
		root = dk;
		(nil, e) = secstore->showvault(conn, secstore->vaultkey(dk));
		if(e != nil){
			secstore->bye(conn);
			return "secstore: " + e;
		}
	}
	(lines, err) := stored(conn, root);
	if(err != nil){
		secstore->bye(conn);
		return err;
	}
	# one of that name: the new key in its place only once it is removed
	new, marks: string;
	found := 0;
	for(; lines != nil; lines = tl lines){
		(nil, w, h, e) := parse(text(hd lines));
		if(e != nil)
			continue;
		if(add != nil && w == who && h != sum){
			secstore->bye(conn);
			return "another key of " + who + "'s is trusted: remove that first";
		}
		if(w == remove || h == sum){
			found = 1;
			continue;
		}
		new += hd lines + "\n";
		marks += w + " " + h + "\n";
	}
	if(add != nil){
		new += add + "\n";
		marks += who + " " + sum + "\n";
	}
	b := secstore->encrypt3(array of byte new, root);
	if(b == nil || secstore->putfile(conn, Name, b) < 0)
		err = sys->sprint("it could not be stored: %r");
	secstore->bye(conn);
	if(err != nil)
		return err;
	# The keys are in secstore.  This says whose, by SHA-384, for the start,
	# which comes before the login and lets no other be added, and for Settings.
	f := dir + "/" + Name;
	if(marks == nil)
		sys->remove(f);
	else {
		mb := array of byte marks;
		fd := sys->create(f, Sys->OWRITE, 8r644);
		if(fd == nil || sys->write(fd, mb, len mb) != len mb)
			return sys->sprint("it is stored, and %s cannot be written: %r", f);
	}
	log := sys->open("/mnt/audit/log", Sys->OWRITE);
	if(log != nil){
		if(add != nil)
			sys->fprint(log, "dist developer trusted name=%s key=%s", who, sum);
		else
			sys->fprint(log, "dist developer removed name=%s", remove);
	}
	return nil;
}

# the lines secstore has.  A file that does not open is from before the
# account's second factor or password was changed: nothing in it is trusted,
# and the next change puts another in its place.
stored(conn: ref Dial->Connection, root: array of byte): (list of string, string)
{
	(file, absent, err) := secstore->fetch(conn, Name, 0);
	if(absent)
		return (nil, nil);
	if(err != nil)
		return (nil, "secstore: " + err);
	b := secstore->decrypt3(file, root, nil, nil);
	if(b == nil)
		return (nil, nil);
	(nil, l) := sys->tokenize(string b, "\n");
	return (l, nil);
}

# a name or a key of a release's: a developer's would pass for it
taken(dir, who, sum: string): string
{
	dirs := dir+"/a/signers" :: dir+"/b/signers" :: nil;
	fd := sys->open(dir, Sys->OREAD);
	if(fd != nil)
		for(;;){
			(n, d) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				if(d[i].name == "keys" || len d[i].name > 5 && d[i].name[0:5] == "keys.")
					dirs = dir + "/" + d[i].name :: dirs;
		}
	for(; dirs != nil; dirs = tl dirs){
		fd = sys->open(hd dirs, Sys->OREAD);
		if(fd == nil)
			continue;
		for(;;){
			(n, d) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++){
				(nil, w, h, e) := parse(slurp(hd dirs + "/" + d[i].name));
				if(e == nil && (w == who || h == sum))
					return who + " is the name of a key of InferNode's own, or its key";
			}
		}
	}
	return nil;
}

slurp(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[16384] of byte;
	n := sys->readn(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

names(dir: string): list of (string, string)
{
	r: list of (string, string);
	(nil, l) := sys->tokenize(slurp(dir + "/" + Name), "\n");
	for(; l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n == 2)
			r = (hd f, hd tl f) :: r;
	}
	return r;
}

grant(dir: string, conn: ref Dial->Connection, root: array of byte): (list of string, string)
{
	# no keys: strict mode is off, and one written here would turn it on
	if(names(dir) == nil || int slurp(Ctl) == 0)
		return (nil, nil);
	who: list of string;
	in := slurp(Signers);
	marks := names(dir);
	(lines, err) := stored(conn, root);
	for(; lines != nil; lines = tl lines){
		t := text(hd lines);
		(nil, w, h, e) := parse(t);
		if(e == nil)
			e = taken(dir, w, h);
		if(e == nil && !has(in, "owner=" + w + " ")){	# not in from a login before
			b := array of byte t;
			fd := sys->open(Signers, Sys->OWRITE);
			if(fd == nil || sys->write(fd, b, len b) != len b)
				e = sys->sprint("%r");
		}
		if(e == nil)
			who = w :: who;
		else
			err = w + ": " + e;
		rest: list of (string, string);
		for(; marks != nil; marks = tl marks)
			if((hd marks).t1 != h)
				rest = hd marks :: rest;
		marks = rest;
	}
	# written there by something other than change
	if(marks != nil && err == nil)
		err = dir + "/" + Name + " has " + (hd marks).t0 + ", whom you did not trust: take them out in Settings";
	return (who, err);
}

has(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if((i == 0 || s[i-1] == '\n') && s[i:i+len t] == t)
			return 1;
	return 0;
}
