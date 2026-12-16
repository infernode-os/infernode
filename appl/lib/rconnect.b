implement Rconnect;

include "sys.m";
	sys: Sys;

include "factotum.m";
	factotum: Factotum;
	Authinfo: import factotum;

include "keyring.m";
include "security.m";
	login: Login;

include "tlspsk.m";
	tlspsk: Tlspsk;

include "rconnect.m";

init(): string
{
	sys = load Sys Sys->PATH;
	login = load Login Login->PATH;
	if(login != nil && login->cnsamode())
		return "rcpu is not available in CNSA mode: 9front's dp9ik and its TLS are classical cryptography, not CNSA 2.0";
	factotum = load Factotum Factotum->PATH;
	if(factotum == nil)
		return sys->sprint("cannot load %s: %r", Factotum->PATH);
	factotum->init();
	tlspsk = load Tlspsk Tlspsk->PATH;
	if(tlspsk == nil)
		return sys->sprint("cannot load %s: %r", Tlspsk->PATH);
	return tlspsk->init();
}

addr(host: string): string
{
	(n, nil) := sys->tokenize(host, "!");
	case n {
	1 =>	return "tcp!"+host+"!17019";
	2 =>	return host+"!17019";
	}
	return host;
}

connect(host, keyspec, script: string): (ref Sys->FD, ref Authinfo, string)
{
	(fd, ai, e) := connect1(host, keyspec, script);
	if(fd != nil)
		return (fd, ai, e);
	# no dp9ik key for the domain: ask for one, as 9front's factotum
	# does at the terminal, and try once more
	dom := needkey(e);
	if(dom == nil)
		return (fd, ai, e);
	(user, kerr) := getkey(host, dom, keyspec);
	if(user == nil){
		if(kerr != nil)
			e += "; " + kerr;
		return (fd, ai, e);
	}
	(fd, ai, e) = connect1(host, keyspec, script);
	if(fd == nil){
		# the key just given did not do: it goes, so the next try asks
		# again rather than failing with it, as Plan 9's factotum drops
		# a key that proves bad
		ctl := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
		if(ctl != nil)
			sys->fprint(ctl, "delkey proto=dp9ik dom=%q user=%q", dom, user);
	}
	return (fd, ai, e);
}

connect1(host, keyspec, script: string): (ref Sys->FD, ref Authinfo, string)
{
	a := addr(host);
	(ok, c) := sys->dial(a, nil);
	if(ok < 0)
		return (nil, nil, sys->sprint("cannot dial %s: %r", a));
	afd := factotum->open();
	if(afd == nil)
		return (nil, nil, sys->sprint("cannot open factotum: %r"));
	ai := factotum->proxy(c.dfd, afd, "proto=p9any role=client "+keyspec);
	afd = nil;
	if(ai == nil)
		# the reason may quote the far end (the domain it offered)
		return (nil, nil, printable(sys->sprint("authentication with %s failed: %r", host), 512));
	if(len ai.secret != 256)
		return (nil, nil, "authentication gave no dp9ik session secret");
	(fd, err) := tlspsk->client(c.dfd, "p9secret", ai.secret);
	for(i := 0; i < len ai.secret; i++)
		ai.secret[i] = byte 0;
	if(fd == nil)
		return (nil, nil, err);
	b := array of byte script;
	n := array of byte sys->sprint("%d\n", len b);
	if(sys->write(fd, n, len n) != len n || sys->write(fd, b, len b) != len b)
		return (nil, nil, sys->sprint("cannot send the script: %r"));
	return (fd, ai, nil);
}

rcquote(s: string): string
{
	r := "'";
	for(i := 0; i < len s; i++){
		if(s[i] == '\'')
			r += "'";
		r[len r] = s[i];
	}
	return r + "'";
}

# the domain a refusal for want of a dp9ik key names ("needkey ...
# dom=9front proto=dp9ik"), or nil
needkey(e: string): string
{
	for(i := 0; i+7 <= len e; i++)
		if(e[i:i+7] == "needkey")
			break;
	if(i+7 > len e)
		return nil;
	(nil, f) := sys->tokenize(e[i+7:], " \t\n");
	dom := "";
	dp9ik := 0;
	for(; f != nil; f = tl f){
		w := hd f;
		if(w == "proto=dp9ik")
			dp9ik = 1;
		else if(len w > 4 && w[0:4] == "dom=")
			dom = w[4:];
	}
	if(!dp9ik || dom == nil)
		return nil;
	# The domain is the far end's word, sent before it has proved
	# anything (p9any's offer): one that is no domain's name is not
	# asked for.
	if(printable(dom, Maxdom) != dom)
		return nil;
	return dom;
}

Maxdom: con 255;	# a domain name's most

# Text that is another machine's, fit to print at the console: control
# characters, and the characters that reorder or break a line, are
# replaced, and no more than max characters are given.  A domain was
# printed as it came, so a cpu server not yet authenticated wrote what
# it liked on the console, escape sequences among it, around the
# prompt for the password.
printable(s: string, max: int): string
{
	r := "";
	for(i := 0; i < len s && i < max; i++){
		c := s[i];
		if(c < ' ' || (c >= 16r7f && c < 16ra0) || c == 16rfffd
		|| (c >= 16r2028 && c <= 16r202e) || (c >= 16r2066 && c <= 16r2069)
		|| c == 16r200e || c == 16r200f || c == 16r61c)
			c = '?';
		r[len r] = c;
	}
	if(len s > max)
		r += "...";
	return r;
}

# Ask at the console for the user and password for dom, as 9front's
# factotum does (factotum(4), "!Adding key"), and give factotum the key.
# The auth server is $auth, or the domain's in ndb, or else the cpu
# server itself, drawterm's default; the prompt says which, since that
# is where the password's proof goes and the domain is only the far
# end's word.  Not asked when there is no console to ask at, or it is
# not answered; and not asked, with the reason, when the console's echo
# cannot be turned off: the password was then read all the same, and
# shown as it was typed.  The user the key is for, or nil and why.
getkey(host, dom, keyspec: string): (string, string)
{
	if(dom == nil || printable(dom, Maxdom) != dom)
		return (nil, "the domain offered is no domain's name");
	cons := sys->open("/dev/cons", Sys->ORDWR);
	if(cons == nil)
		return (nil, nil);
	user := attr(keyspec, "user");
	if(user == nil)
		user = readfile("/dev/user");
	auth := "";	# to go in the key
	asked := attr(keyspec, "auth");
	if(asked == nil){
		if(ndbauth(dom))
			asked = "the one /lib/ndb/local names for authdom=" + dom;
		else{
			auth = readfile("/env/auth");
			if(auth == nil){
				(n, l) := sys->tokenize(addr(host), "!");
				if(n >= 2)
					auth = hd l + "!" + hd tl l + "!567";
			}
			if(auth != nil){
				(n, nil) := sys->tokenize(auth, "!");
				if(n == 1)
					auth = "tcp!" + auth + "!567";
			}
			asked = auth;
		}
	}
	sys->fprint(cons, "!Adding key: dom=%s proto=dp9ik\n", printable(dom, Maxdom));
	sys->fprint(cons, "auth server: %s\n", printable(asked, Maxdom));
	sys->fprint(cons, "user[%s]: ", printable(user, Maxdom));
	(u, ok) := readline(cons);
	if(!ok)
		return (nil, nil);
	if(u != nil)
		user = u;
	ctl := sys->open("/dev/consctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "rawon") < 0){
		why := sys->sprint("no password asked for: the console's echo cannot be turned off: %r");
		sys->fprint(cons, "!%s\n", why);
		return (nil, why);
	}
	sys->fprint(cons, "password: ");
	(pw, pok) := readline(cons);
	ctl = nil;	# echo back on
	sys->fprint(cons, "\n!\n");
	if(!pok || pw == nil)
		return (nil, nil);
	key := sys->sprint("key proto=dp9ik dom=%q user=%q !password=%q", dom, user, pw);
	if(auth != nil)
		key += sys->sprint(" auth=%q", auth);
	pw = nil;
	fd := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
	if(fd == nil)
		return (nil, nil);
	b := array of byte key;
	key = nil;
	r := sys->write(fd, b, len b) == len b;
	for(i := 0; i < len b; i++)
		b[i] = byte 0;
	if(!r)
		return (nil, nil);
	return (user, nil);
}

# a line typed at the console (echoed by the console unless it is raw)
readline(cons: ref Sys->FD): (string, int)
{
	s := "";
	b := array[1] of byte;
	for(;;){
		n := sys->read(cons, b, 1);
		if(n <= 0)
			return (s, s != nil);
		c := int b[0];
		case c {
		'\n' or '\r' =>
			return (s, 1);
		'\b' or 16r7F =>
			if(s != nil)
				s = s[0:len s - 1];
		16r04 =>	# ^D
			return (s, s != nil);
		* =>
			s[len s] = c;
		}
	}
}

# an attribute's value in a key specification
attr(spec, name: string): string
{
	(nil, f) := sys->tokenize(spec, " \t");
	for(; f != nil; f = tl f){
		w := hd f;
		if(len w > len name && w[0:len name+1] == name+"=")
			return w[len name+1:];
	}
	return nil;
}

# whether ndb names the domain's auth server, as p9any looks for it
ndbauth(dom: string): int
{
	s := readfile("/lib/ndb/local");
	(nil, f) := sys->tokenize(s, " \t\n");
	for(; f != nil; f = tl f)
		if(hd f == "authdom="+dom)
			return 1;
	return 0;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[8192] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	s := string b[0:n];
	while(s != nil && (s[len s-1] == '\n' || s[len s-1] == ' '))
		s = s[0:len s-1];
	return s;
}
