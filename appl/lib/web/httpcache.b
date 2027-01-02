implement Httpcache;

#
# httpcache - see httpcache.m.  Of RFC 9111, what a private cache of
# whole answers needs: no ranges, no heuristic freshness (an answer that
# does not say how long it is good for is asked about again), and
# nothing kept that says no-store.
#

include "sys.m";
	sys: Sys;
include "daytime.m";
	daytime: Daytime;
include "web/httpcache.m";

entries: list of ref Entry;
held := 0;	# bytes
uses := 0;
lock: chan of int;

init(): string
{
	sys = load Sys Sys->PATH;
	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return sys->sprint("httpcache: cannot load %s: %r", Daytime->PATH);
	lock = chan[1] of int;
	return nil;
}

find(key: string, asked: list of string): ref Entry
{
	lock <-= 1;
	e := find1(key, asked);
	if(e != nil)
		e.used = ++uses;
	<-lock;
	return e;
}

find1(key: string, asked: list of string): ref Entry
{
	for(l := entries; l != nil; l = tl l)
		if((e := hd l).key == key) {
			for(v := e.vary; v != nil && header(asked, (hd v).t0) == (hd v).t1; v = tl v)
				;
			if(v == nil)
				return e;
		}
	return nil;
}

fresh(e: ref Entry): int
{
	return e.until > daytime->now();
}

validators(e: ref Entry): list of string
{
	h := lines(e.header);
	r: list of string;
	if((t := header(h, "etag")) != nil)
		r = "If-None-Match: " + t :: r;
	if((m := header(h, "last-modified")) != nil)
		r = "If-Modified-Since: " + m :: r;
	return r;
}

keep(key: string, asked: list of string, status, ctype, hdr: string, body: array of byte): int
{
	h := lines(hdr);
	if(len body > Mostone || directive(h, "no-store").t0)
		return 0;
	vary: list of (string, string);
	(nil, vl) := sys->tokenize(header(h, "vary"), ", \t");
	for(; vl != nil; vl = tl vl) {
		if(hd vl == "*")
			return 0;
		vary = (lower(hd vl), header(asked, lower(hd vl))) :: vary;
	}
	e := ref Entry(key, vary, status, ctype, hdr, body, goodtill(h), 0);
	if(!fresh(e) && validators(e) == nil)
		return 0;
	lock <-= 1;
	if((was := find1(key, asked)) != nil)
		drop(was);
	e.used = ++uses;
	entries = e :: entries;
	held += size(e);
	while(held > Most) {
		old := e;
		for(l := entries; l != nil; l = tl l)
			if((hd l).used < old.used)
				old = hd l;
		if(old == e)
			break;
		drop(old);
	}
	<-lock;
	return 1;
}

renew(e: ref Entry, hdr: string)
{
	# the 304's own headers in place of those kept, but for what says
	# how long a body is
	n := "";
	new := lines(hdr);
	for(l := lines(e.header); l != nil; l = tl l)
		if(header(new, (nm := lower(nameof(hd l)))) == nil || nm == "content-length" || nm == "content-encoding" || nm == "content-type")
			n += hd l + "\n";
	for(l = new; l != nil; l = tl l)
		case lower(nameof(hd l)) {
		"content-length" or "content-encoding" or "content-type" or "transfer-encoding" =>
			;
		* =>
			n += hd l + "\n";
		}
	lock <-= 1;
	held -= size(e);
	e.header = n;
	e.until = goodtill(lines(n));
	held += size(e);
	<-lock;
}

forget(key: string)
{
	lock <-= 1;
	for(l := entries; l != nil; l = tl l)
		if((hd l).key == key)
			drop(hd l);
	<-lock;
}

drop(e: ref Entry)
{
	r: list of ref Entry;
	for(l := entries; l != nil; l = tl l)
		if(hd l != e)
			r = hd l :: r;
		else
			held -= size(e);
	entries = r;
}

size(e: ref Entry): int
{
	return len e.body + len e.header + len e.key + 200;
}

# until when an answer with the headers h is fresh: 0 if it is not
goodtill(h: list of string): int
{
	now := daytime->now();
	if(directive(h, "no-cache").t0)
		return 0;
	(said, age) := directive(h, "max-age");
	life := big 0;
	if(said) {
		if(age == nil || age[0] < '0' || age[0] > '9')
			return 0;
		life = big age;
	} else if((x := header(h, "expires")) != nil) {
		t := daytime->string2tm(x);
		if(t == nil)
			return 0;
		from := now;
		if((d := daytime->string2tm(header(h, "date"))) != nil)
			from = daytime->tm2epoch(d);
		life = big daytime->tm2epoch(t) - big from;
	}
	if((a := header(h, "age")) != nil && a[0] >= '0' && a[0] <= '9')
		life -= big a;
	if(life <= big 0)
		return 0;
	if(life > big (365 * 24 * 3600))
		life = big (365 * 24 * 3600);
	return now + int life;
}

# whether Cache-Control says d, and what of it
directive(h: list of string, d: string): (int, string)
{
	(nil, l) := sys->tokenize(header(h, "cache-control"), ",");
	for(; l != nil; l = tl l) {
		s := trim(hd l);
		for(i := 0; i < len s && s[i] != '='; i++)
			;
		if(lower(trim(s[0:i])) == d) {
			v := "";
			if(i < len s)
				v = trim(s[i+1:]);
			if(len v > 1 && v[0] == '"' && v[len v-1] == '"')
				v = v[1:len v-1];
			return (1, v);
		}
	}
	return (0, nil);
}

lines(s: string): list of string
{
	(nil, l) := sys->tokenize(s, "\r\n");
	return l;
}

nameof(s: string): string
{
	for(i := 0; i < len s && s[i] != ':'; i++)
		;
	return trim(s[0:i]);
}

# the value of the header name of l, those of several listed; "" for none
header(l: list of string, name: string): string
{
	r := "";
	for(; l != nil; l = tl l) {
		s := hd l;
		n := nameof(s);
		if(lower(n) != name)
			continue;
		for(i := 0; i < len s && s[i] != ':'; i++)
			;
		if(r != nil)
			r += ", ";
		if(i < len s)
			r += trim(s[i+1:]);
	}
	return r;
}

trim(s: string): string
{
	i := 0;
	n := len s;
	while(i < n && (s[i] == ' ' || s[i] == '\t'))
		i++;
	while(n > i && (s[n-1] == ' ' || s[n-1] == '\t'))
		n--;
	return s[i:n];
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}
