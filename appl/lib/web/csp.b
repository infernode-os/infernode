implement Csp;

#
# csp.b - what a document's Content Security Policy lets it load, and
# which of its inline styles apply.  See csp.m.
#

include "sys.m";
include "string.m";
	str: String;
include "keyring.m";
	kr: Keyring;
include "encoding.m";
	base64: Encoding;
include "web/dom.m";
	dom: Dom;
	Doc, Policy: import dom;
include "web/csp.m";

Maxtold: con 200;	# what is remembered as told of
Sample: con 40;

init(d: Dom)
{
	dom = d;
	str = load String String->PATH;
	kr = load Keyring Keyring->PATH;
	base64 = load Encoding Encoding->BASE64PATH;
}

add(d: ref Doc, text: string, report, from: int, own: string)
{
	l: list of ref Policy;
	(np, pl) := split(text, ',');
	for(; np > 0; (np, pl) = (np - 1, tl pl)) {
		dirs: list of (string, list of string);
		(nd, dl) := split(hd pl, ';');
		for(; nd > 0; (nd, dl) = (nd - 1, tl dl)) {
			w := words(hd dl);
			if(w == nil)
				continue;
			k := str->tolower(hd w);
			if(!has(dirs, k))	# (the first of a name counts)
				dirs = (k, tl w) :: dirs;
		}
		if(dirs != nil)
			l = ref Policy(report, from, own, trim(hd pl), dirs, 0) :: l;
	}
	# (l is the last first: after those there are)
	n := l;
	for(l = nil; n != nil; n = tl n)
		l = hd n :: l;
	r: list of ref Policy;
	for(n = d.policies; n != nil; n = tl n)
		r = hd n :: r;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	d.policies = l;
}

give(d, from: ref Doc, top: int)
{
	r, l: list of ref Policy;
	for(l = from.policies; l != nil; l = tl l) {
		p := ref *hd l;
		p.given = top || p.given;
		p.from = 0;
		r = p :: r;
	}
	l = d.policies;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	d.policies = l;
}

# whether all d has were given it
allgiven(d: ref Doc): int
{
	for(l := d.policies; l != nil; l = tl l)
		if(!(hd l).given)
			return 0;
	return 1;
}

meta(d: ref Doc, n: int, own: string)
{
	if(d.nodes[n].tag != Dom->Tmeta || str->tolower(trim(d.attr(n, "http-equiv"))) != "content-security-policy")
		return;
	p := d.nodes[n].parent;
	if(p == 0 || d.nodes[p].tag != Dom->Thead)
		return;
	for(l := d.policies; l != nil; l = tl l)
		if((hd l).from == n)
			return;
	add(d, d.attr(n, "content"), 0, n, own);
}

metas(d: ref Doc, own: string)
{
	h := d.find(1, Dom->Thead);
	if(h == 0)
		return;
	for(n := d.nodes[h].first; n != 0; n = d.nodes[n].next)
		meta(d, n, own);
}

hide(d: ref Doc)
{
	for(n := 1; n < d.n; n++) {
		if(d.nodes[n].kind != Dom->Element || (v := d.attr(n, "nonce")) == nil)
			continue;
		for(p := d.nodes[n].parent; p != 0 && d.nodes[p].tag != Dom->Ttemplate; p = d.nodes[p].parent)
			;
		if(p != 0)	# (not in the page until a script puts it there)
			continue;
		d.setattr(n, "\u0000nonce", v);
		d.setattr(n, "nonce", "");
	}
}

# the directives that speak for what, its own first (CSP3 6.8.3)
speak(what: string): list of string
{
	case what {
	"script-src-elem" or "script-src-attr" =>
		return what :: "script-src" :: "default-src" :: nil;
	"style-src-elem" or "style-src-attr" =>
		return what :: "style-src" :: "default-src" :: nil;
	"worker-src" =>
		return what :: "child-src" :: "script-src" :: "default-src" :: nil;
	"frame-src" =>
		return what :: "child-src" :: "default-src" :: nil;
	"script-src" or "style-src" or "img-src" or "font-src" or "media-src" or "connect-src" or
	"object-src" or "manifest-src" or "child-src" =>
		return what :: "default-src" :: nil;
	}
	return what :: nil;
}

# what policy p says of what: whether it does, and the sources it takes
says(p: ref Policy, what: string): (int, list of string)
{
	for(l := speak(what); l != nil; l = tl l)
		for(d := p.dirs; d != nil; d = tl d)
			if((hd d).t0 == hd l)
				return (1, (hd d).t1);
	return (0, nil);
}

url(d: ref Doc, what: string, n: int, u: string, sent: int): int
{
	return url1(d, what, n, u, u, sent);
}

led(d: ref Doc, what: string, n: int, u, final: string): int
{
	return url1(d, what, n, final, u, 1);
}

url1(d: ref Doc, what: string, n: int, u, asked: string, sent: int): int
{
	ok := 1;
	for(l := d.policies; l != nil; l = tl l) {
		p := hd l;
		(some, src) := says(p, what);
		if(!some || takes(src, u, p.own, sent))
			continue;
		if(u == "" && src != nil && !(tl src == nil && str->tolower(hd src) == "'none'"))
			continue;	# (no address: kept out where every one is)
		if((what == "style-src-elem" || what == "script-src-elem") && n > 0 && noncein(src, nonceof(d, n)))
			continue;
		tell(d, p, what, blockedurl(asked), "", n);
		if(!p.report)
			ok = 0;
	}
	return ok;
}

inline(d: ref Doc, what: string, n: int, text: string): int
{
	ok := 1;
	for(l := d.policies; l != nil; l = tl l) {
		p := hd l;
		if(p.from > n)	# (what came before the <meta> is not its business)
			continue;
		(some, src) := says(p, what);
		if(!some || inlineok(d, src, what, n, text))
			continue;
		sample := "";
		if(anyof(src, "'report-sample'")) {
			sample = text;
			if(len sample > Sample)
				sample = sample[0:Sample];
		}
		tell(d, p, what, "inline", sample, n);
		if(!p.report)
			ok = 0;
	}
	return ok;
}

# CSP3 6.7.3.3: whether the element matches a source list, for its text
inlineok(d: ref Doc, src: list of string, what: string, n: int, text: string): int
{
	unsafe := 0;
	strict := 0;
	hashes := 0;
	for(l := src; l != nil; l = tl l) {
		k := str->tolower(hd l);
		if(k == "'unsafe-inline'")
			unsafe = 1;
		else if(k == "'unsafe-hashes'")
			hashes = 1;
		else if(prefix(k, "'nonce-") || prefix(k, "'sha256-") || prefix(k, "'sha384-") || prefix(k, "'sha512-"))
			strict = 1;
		else if(k == "'strict-dynamic'" && prefix(what, "script-"))
			strict = 1;
	}
	if(unsafe && !strict)
		return 1;
	elem := len what > 5 && what[len what - 5:] == "-elem";
	if(elem && noncein(src, nonceof(d, n)))
		return 1;
	if(!elem && !hashes)
		return 0;
	b := array of byte text;
	for(l = src; l != nil; l = tl l) {
		s := hd l;
		k := str->tolower(s);
		if(len s < 10 || s[len s - 1] != '\'')
			continue;
		dig: array of byte;
		if(prefix(k, "'sha256-")) {
			dig = array[Keyring->SHA256dlen] of byte;
			kr->sha256(b, len b, dig, nil);
		} else if(prefix(k, "'sha384-")) {
			dig = array[Keyring->SHA384dlen] of byte;
			kr->sha384(b, len b, dig, nil);
		} else if(prefix(k, "'sha512-")) {
			dig = array[Keyring->SHA512dlen] of byte;
			kr->sha512(b, len b, dig, nil);
		} else
			continue;
		if(plain64(s[8:len s - 1]) == plain64(base64->enc(dig)))
			return 1;
	}
	return 0;
}

# base64 as it is, whichever alphabet, and with no padding
plain64(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '-')
			s[i] = '+';
		else if(s[i] == '_')
			s[i] = '/';
	while(len s > 0 && s[len s - 1] == '=')
		s = s[0:len s - 1];
	return s;
}

# an element's nonce: as its script set it, or its attribute
nonceof(d: ref Doc, n: int): string
{
	if(d.hasattr(n, "\u0000nonce"))
		return trim(d.attr(n, "\u0000nonce"));
	return trim(d.attr(n, "nonce"));
}

noncein(src: list of string, nonce: string): int
{
	if(nonce == nil)
		return 0;
	for(; src != nil; src = tl src) {
		s := hd src;
		if(len s > 8 && str->tolower(s[0:7]) == "'nonce-" && s[len s - 1] == '\'' && s[7:len s - 1] == nonce)
			return 1;
	}
	return 0;
}

# CSP3 6.7.2.7: whether a source list takes the address u, for a
# document at own; sent: u is where a server sent the asker on to, whose
# path is not looked at (it would tell what the server said)
takes(src: list of string, u, own: string, sent: int): int
{
	(us, uh, up, upath) := parts(u);
	(ss, sh, sp, nil) := parts(own);
	for(; src != nil; src = tl src) {
		s := hd src;
		k := str->tolower(s);
		case k {
		"'none'" or "'report-sample'" or "'unsafe-inline'" or "'unsafe-eval'" or "'unsafe-hashes'" or "'strict-dynamic'" =>
			continue;
		"*" =>
			if(us == "http" || us == "https" || us == "ws" || us == "wss" || us == ss)
				return 1;
			continue;
		"'self'" =>
			if(sh != nil && uh == sh && (us == ss && up == sp ||
			   (up == sp || up == portof(us) && sp == portof(ss)) && (us == "https" || us == "wss" || ss == "http" && us == "ws")))
				return 1;
			continue;
		}
		if(k[0] == '\'')
			continue;
		if(k[len k - 1] == ':' && index(k, "/") < 0) {	# a scheme
			if(schemeok(k[0:len k - 1], us))
				return 1;
			continue;
		}
		if(uh == nil)
			continue;
		if((i := index(k, "://")) >= 0) {
			if(!schemeok(k[0:i], us))
				continue;
			(k, s) = (k[i + 3:], s[i + 3:]);
		} else if(!schemeok(ss, us))
			continue;
		path := "";
		if((i = index(k, "/")) >= 0)
			(k, path) = (k[0:i], s[i:]);
		port := "";
		if((i = index(k, ":")) >= 0)
			(k, port) = (k[0:i], k[i + 1:]);
		if(k != "*") {
			if(prefix(k, "*.")) {
				t := k[1:];
				if(len uh <= len t || uh[len uh - len t:] != t)
					continue;
			} else if(k != uh)
				continue;
		}
		if(port == "") {
			if(up != portof(us))
				continue;
		} else if(port != "*" && port != up && !(port == "80" && up == "443"))
			continue;
		if(path != "" && path != "/" && !sent) {
			want := unpct(path);
			have := unpct(upath);
			if(want[len want - 1] == '/') {
				if(!prefix(have, want))
					continue;
			} else if(have != want)
				continue;
		}
		return 1;
	}
	return 0;
}

schemeok(a, b: string): int
{
	return a == b || a == "http" && (b == "https" || b == "ws" || b == "wss") ||
		a == "ws" && (b == "wss" || b == "http" || b == "https") || a == "wss" && b == "https";
}

portof(scheme: string): string
{
	case scheme {
	"http" or "ws" =>	return "80";
	"https" or "wss" =>	return "443";
	}
	return "";
}

# an address's scheme, host, port and path; no host where it has none
parts(u: string): (string, string, string, string)
{
	i := index(u, ":");
	if(i < 0)
		return ("", nil, "", "");
	s := str->tolower(u[0:i]);
	if(i + 2 >= len u || u[i + 1] != '/' || u[i + 2] != '/')
		return (s, nil, "", u[i + 1:]);
	r := u[i + 3:];
	for(j := 0; j < len r && r[j] != '/' && r[j] != '?' && r[j] != '#'; j++)
		;
	(h, path) := (r[0:j], r[j:]);
	for(j = 0; j < len path && path[j] != '?' && path[j] != '#'; j++)
		;
	path = path[0:j];
	if(path == "")
		path = "/";
	for(j = len h - 1; j >= 0; j--)
		if(h[j] == '@') {
			h = h[j + 1:];
			break;
		}
	port := portof(s);
	for(j = len h - 1; j >= 0 && h[j] >= '0' && h[j] <= '9'; j--)
		;
	if(j >= 0 && h[j] == ':')
		(h, port) = (h[0:j], h[j + 1:]);
	return (s, str->tolower(h), port, path);
}

# an address as a report has it: no more of one that has no host than its scheme
blockedurl(u: string): string
{
	(s, h, nil, nil) := parts(u);
	if(h == nil)
		return s;
	for(i := 0; i < len u && u[i] != '#'; i++)
		;
	return u[0:i];
}

# (what is asked again and again, at each restyle, is told once)
tell(d: ref Doc, p: ref Policy, what, blocked, sample: string, n: int)
{
	if(what == "base-uri")	# (csp.js says this one: it has the address whenever a script asks for it)
		return;
	k := 0;
	for(l := d.csptold; l != nil; l = tl l) {
		t := hd l;
		if(t.p == p && t.what == what && t.blocked == blocked && t.sample == sample && t.node == n)
			return;
		if(++k >= Maxtold)
			return;
	}
	d.csptold = ref Dom->Told(p, what, blocked, sample, n, 0) :: d.csptold;
}

has(l: list of (string, list of string), k: string): int
{
	for(; l != nil; l = tl l)
		if((hd l).t0 == k)
			return 1;
	return 0;
}

anyof(l: list of string, k: string): int
{
	for(; l != nil; l = tl l)
		if(str->tolower(hd l) == k)
			return 1;
	return 0;
}

split(s: string, c: int): (int, list of string)
{
	l: list of string;
	n := 0;
	j := len s;
	for(i := len s - 1; i >= -1; i--)
		if(i < 0 || s[i] == c) {
			l = s[i + 1:j] :: l;
			n++;
			j = i;
		}
	return (n, l);
}

isws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

words(s: string): list of string
{
	l: list of string;
	for(i := len s; i > 0; ) {
		while(i > 0 && isws(s[i - 1]))
			i--;
		j := i;
		while(i > 0 && !isws(s[i - 1]))
			i--;
		if(i < j)
			l = s[i:j] :: l;
	}
	return l;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && isws(s[i]))
		i++;
	j := len s;
	while(j > i && isws(s[j - 1]))
		j--;
	return s[i:j];
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

index(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i + len t] == t)
			return i;
	return -1;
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

unpct(s: string): string
{
	b := array of byte s;
	n := 0;
	for(i := 0; i < len b; i++)
		if(int b[i] == '%' && i + 2 < len b && (h := hexval(int b[i + 1])) >= 0 && (l := hexval(int b[i + 2])) >= 0) {
			b[n++] = byte (h << 4 | l);
			i += 2;
		} else
			b[n++] = b[i];
	return string b[0:n];
}
