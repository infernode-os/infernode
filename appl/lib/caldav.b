implement Caldav;

#
# caldav - WebDAV/CalDAV request bodies and Multi-Status reading.
# See module/caldav.m for the contract.
#
# The reader is a small XML scanner, not a general parser: it builds
# the element tree of one answer (elements by local name, their text
# kept exactly), refuses what is not well nested, and bounds depth and
# size, since the text comes from a server.  Namespace declarations are
# not resolved: the elements read have the same meaning under DAV: and
# the CalDAV namespace, and no server sends two elements with one local
# name and different meanings in a Multi-Status.
#

include "sys.m";
	sys: Sys;

include "caldav.m";

MAXDEPTH: con 64;
MAXBODY: con 64*1024*1024;

Elem: adt {
	name: string;		# local name
	kids: list of ref Elem;	# in document order once closed
	text: string;		# its own text, children's left out
};

init(): string
{
	sys = load Sys Sys->PATH;
	return nil;
}

#
# The scanner.
#

local(name: string): string
{
	for(i := len name - 1; i >= 0; i--)
		if(name[i] == ':')
			return name[i+1:];
	return name;
}

isnamec(c: int): int
{
	return c != ' ' && c != '\t' && c != '\r' && c != '\n' && c != '>' && c != '/' && c != '=';
}

# index of sub in s from i, or -1
find(s, sub: string, i: int): int
{
	n := len sub;
	for(; i + n <= len s; i++)
		if(s[i:i+n] == sub)
			return i;
	return -1;
}

reverse(l: list of ref Elem): list of ref Elem
{
	r: list of ref Elem;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

entity(s: string, i: int): (string, int)
{
	# s[i] is '&'
	j := i + 1;
	while(j < len s && j - i < 12 && s[j] != ';')
		j++;
	if(j >= len s || s[j] != ';')
		return ("&", i + 1);
	e := s[i+1:j];
	case e {
	"lt" =>   return ("<", j + 1);
	"gt" =>   return (">", j + 1);
	"amp" =>  return ("&", j + 1);
	"quot" => return ("\"", j + 1);
	"apos" => return ("'", j + 1);
	}
	if(len e >= 2 && e[0] == '#') {
		n := 0;
		ok := 1;
		if(e[1] == 'x' || e[1] == 'X') {
			if(len e < 3)
				ok = 0;
			for(k := 2; k < len e && ok; k++) {
				c := e[k];
				case c {
				'0' to '9' => n = n*16 + c - '0';
				'a' to 'f' => n = n*16 + c - 'a' + 10;
				'A' to 'F' => n = n*16 + c - 'A' + 10;
				* => ok = 0;
				}
				if(n > 16r10FFFF)
					ok = 0;
			}
		} else {
			for(k := 1; k < len e && ok; k++) {
				c := e[k];
				if(c < '0' || c > '9')
					ok = 0;
				else
					n = n*10 + c - '0';
				if(n > 16r10FFFF)
					ok = 0;
			}
		}
		if(ok && n > 0) {
			r := "";
			r[0] = n;
			return (r, j + 1);
		}
	}
	return ("&", i + 1);
}

decode(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '&')
			break;
	if(i == len s)
		return s;
	r := s[0:i];
	while(i < len s) {
		if(s[i] == '&') {
			(t, j) := entity(s, i);
			r += t;
			i = j;
		} else {
			r[len r] = s[i];
			i++;
		}
	}
	return r;
}

# The element tree of a document: its root element.
scan(s: string): (ref Elem, string)
{
	stack: list of ref Elem;
	root: ref Elem;
	depth := 0;
	i := 0;
	while(i < len s) {
		if(s[i] != '<') {
			j := i;
			while(j < len s && s[j] != '<')
				j++;
			if(stack != nil)
				(hd stack).text += decode(s[i:j]);
			else if(!blank(s[i:j]))
				return (nil, "text outside the document element");
			i = j;
			continue;
		}
		if(i + 1 < len s && s[i+1] == '?') {
			j := find(s, "?>", i);
			if(j < 0)
				return (nil, "unterminated processing instruction");
			i = j + 2;
			continue;
		}
		if(i + 3 < len s && s[i:i+4] == "<!--") {
			j := find(s, "-->", i + 4);
			if(j < 0)
				return (nil, "unterminated comment");
			i = j + 3;
			continue;
		}
		if(i + 8 < len s && s[i:i+9] == "<![CDATA[") {
			j := find(s, "]]>", i + 9);
			if(j < 0)
				return (nil, "unterminated CDATA");
			if(stack == nil)
				return (nil, "CDATA outside the document element");
			(hd stack).text += s[i+9:j];
			i = j + 3;
			continue;
		}
		if(i + 1 < len s && s[i+1] == '!') {
			j := find(s, ">", i);
			if(j < 0)
				return (nil, "unterminated declaration");
			i = j + 1;
			continue;
		}
		if(i + 1 < len s && s[i+1] == '/') {
			j := i + 2;
			while(j < len s && isnamec(s[j]))
				j++;
			name := local(s[i+2:j]);
			while(j < len s && (s[j] == ' ' || s[j] == '\t' || s[j] == '\r' || s[j] == '\n'))
				j++;
			if(j >= len s || s[j] != '>')
				return (nil, "malformed end tag");
			if(stack == nil || (hd stack).name != name)
				return (nil, "end tag " + name + " does not match");
			e := hd stack;
			e.kids = reverse(e.kids);
			stack = tl stack;
			depth--;
			if(stack == nil)
				root = e;
			i = j + 1;
			continue;
		}
		# a start tag
		if(root != nil)
			return (nil, "more than one document element");
		j := i + 1;
		while(j < len s && isnamec(s[j]))
			j++;
		if(j == i + 1)
			return (nil, "malformed tag");
		e := ref Elem(local(s[i+1:j]), nil, "");
		# attributes: skipped, quotes respected
		empty := 0;
		for(;;) {
			if(j >= len s)
				return (nil, "unterminated tag");
			c := s[j];
			if(c == '"' || c == '\'') {
				k := j + 1;
				while(k < len s && s[k] != c)
					k++;
				if(k >= len s)
					return (nil, "unterminated attribute");
				j = k + 1;
				continue;
			}
			if(c == '>')
				break;
			if(c == '/' && j + 1 < len s && s[j+1] == '>') {
				empty = 1;
				j++;
				break;
			}
			j++;
		}
		i = j + 1;
		if(stack != nil)
			(hd stack).kids = e :: (hd stack).kids;
		if(empty) {
			if(stack == nil)
				root = e;
			continue;
		}
		depth++;
		if(depth > MAXDEPTH)
			return (nil, "elements nested too deep");
		stack = e :: stack;
	}
	if(stack != nil)
		return (nil, "document ends inside " + (hd stack).name);
	if(root == nil)
		return (nil, "no document element");
	return (root, nil);
}

blank(s: string): int
{
	for(i := 0; i < len s; i++)
		case s[i] {
		' ' or '\t' or '\r' or '\n' => ;
		* => return 0;
		}
	return 1;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

kid(e: ref Elem, name: string): ref Elem
{
	for(l := e.kids; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	return nil;
}

#
# Multi-Status.
#

multistatus(body: string): (list of ref Resp, string, string)
{
	if(len body > MAXBODY)
		return (nil, nil, "answer too long");
	(root, err) := scan(body);
	if(err != nil)
		return (nil, nil, "multistatus: " + err);
	if(root.name != "multistatus")
		return (nil, nil, "multistatus: the answer is a " + root.name);
	resps: list of ref Resp;
	token: string;
	for(l := root.kids; l != nil; l = tl l) {
		e := hd l;
		case e.name {
		"sync-token" =>
			token = trim(e.text);
		"response" =>
			r := response(e);
			if(r != nil)
				resps = r :: resps;
		}
	}
	rl: list of ref Resp;
	for(; resps != nil; resps = tl resps)
		rl = hd resps :: rl;
	return (rl, token, nil);
}

response(e: ref Elem): ref Resp
{
	r := ref Resp(nil, 0, nil, nil, nil, nil, nil, 0, 0);
	h := kid(e, "href");
	if(h == nil)
		return nil;
	r.href = trim(h.text);
	if((s := kid(e, "status")) != nil)
		r.status = statuscode(trim(s.text));
	for(l := e.kids; l != nil; l = tl l) {
		ps := hd l;
		if(ps.name != "propstat")
			continue;
		st := 200;
		if((pst := kid(ps, "status")) != nil)
			st = statuscode(trim(pst.text));
		if(r.status == 0 || r.status >= 300 && st < 300)
			r.status = st;
		if(st < 200 || st >= 300)
			continue;
		p := kid(ps, "prop");
		if(p == nil)
			continue;
		for(pl := p.kids; pl != nil; pl = tl pl) {
			v := hd pl;
			case v.name {
			"getetag" =>
				r.etag = trim(v.text);
			"calendar-data" =>
				r.caldata = icstext(v.text);
			"displayname" =>
				r.displayname = trim(v.text);
			"getctag" =>
				r.ctag = trim(v.text);
			"sync-token" =>
				r.synctoken = trim(v.text);
			"resourcetype" =>
				for(tl0 := v.kids; tl0 != nil; tl0 = tl tl0)
					case (hd tl0).name {
					"collection" => r.collection = 1;
					"calendar" =>   r.calendar = 1;
					}
			}
		}
	}
	return r;
}

# An iCalendar body from calendar-data: the white space the XML put
# round it taken off, ending in one line break of its own kind.
icstext(s: string): string
{
	s = trim(s);
	if(s == nil)
		return nil;
	if(find(s, "\r\n", 0) >= 0)
		return s + "\r\n";
	return s + "\n";
}

#
# Request bodies.
#

XMLHDR: con "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n";

propfindcoll(): string
{
	return XMLHDR +
		"<d:propfind xmlns:d=\"DAV:\" xmlns:cs=\"http://calendarserver.org/ns/\">\n" +
		" <d:prop><d:displayname/><cs:getctag/><d:sync-token/><d:resourcetype/></d:prop>\n" +
		"</d:propfind>\n";
}

propfindmembers(): string
{
	return XMLHDR +
		"<d:propfind xmlns:d=\"DAV:\">\n" +
		" <d:prop><d:getetag/><d:resourcetype/></d:prop>\n" +
		"</d:propfind>\n";
}

synccollection(token: string): string
{
	return XMLHDR +
		"<d:sync-collection xmlns:d=\"DAV:\">\n" +
		" <d:sync-token>" + xmlesc(token) + "</d:sync-token>\n" +
		" <d:sync-level>1</d:sync-level>\n" +
		" <d:prop><d:getetag/></d:prop>\n" +
		"</d:sync-collection>\n";
}

multiget(hrefs: list of string): string
{
	s := XMLHDR +
		"<c:calendar-multiget xmlns:d=\"DAV:\" xmlns:c=\"urn:ietf:params:xml:ns:caldav\">\n" +
		" <d:prop><d:getetag/><c:calendar-data/></d:prop>\n";
	for(; hrefs != nil; hrefs = tl hrefs)
		s += " <d:href>" + xmlesc(hd hrefs) + "</d:href>\n";
	return s + "</c:calendar-multiget>\n";
}

xmlesc(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'<' => r += "&lt;";
		'>' => r += "&gt;";
		'&' => r += "&amp;";
		'"' => r += "&quot;";
		* =>   r[len r] = s[i];
		}
	return r;
}

#
# Status lines, URLs and hrefs.
#

statuscode(line: string): int
{
	# "HTTP/1.1 207 Multi-Status"
	i := 0;
	while(i < len line && line[i] != ' ')
		i++;
	while(i < len line && line[i] == ' ')
		i++;
	n := 0;
	k := 0;
	for(; i < len line && line[i] >= '0' && line[i] <= '9' && k < 3; i++) {
		n = n*10 + line[i] - '0';
		k++;
	}
	if(k != 3)
		return 0;
	return n;
}

# index just past "scheme://host[:port]", or 0 if url is a path
hostend(url: string): (int, int)
{
	s := find(url, "://", 0);
	if(s < 0)
		return (0, 0);
	i := s + 3;
	while(i < len url && url[i] != '/' && url[i] != '?' && url[i] != '#')
		i++;
	return (s + 3, i);
}

urlpath(url: string): string
{
	(nil, e) := hostend(url);
	p := url[e:];
	for(i := 0; i < len p; i++)
		if(p[i] == '?' || p[i] == '#')
			return p[0:i];
	if(p == nil)
		return "/";
	return p;
}

urlorigin(url: string): string
{
	(nil, e) := hostend(url);
	return url[0:e];
}

urlhost(url: string): string
{
	(b, e) := hostend(url);
	h := url[b:e];
	for(i := len h - 1; i >= 0; i--)
		if(h[i] == '@') {
			h = h[i+1:];
			break;
		}
	if(len h > 0 && h[0] == '[') {
		for(i = 0; i < len h; i++)
			if(h[i] == ']')
				return h[0:i+1];
		return h;
	}
	for(i = 0; i < len h; i++)
		if(h[i] == ':')
			return h[0:i];
	return h;
}

hexval(c: int): int
{
	case c {
	'0' to '9' => return c - '0';
	'a' to 'f' => return c - 'a' + 10;
	'A' to 'F' => return c - 'A' + 10;
	}
	return -1;
}

unescape(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '%')
			break;
	if(i == len s)
		return s;
	b := array of byte s;
	o := array[len b] of byte;
	n := 0;
	for(i = 0; i < len b; i++) {
		if(b[i] == byte '%') {
			if(i + 2 >= len b)
				return nil;
			h := hexval(int b[i+1]);
			l := hexval(int b[i+2]);
			if(h < 0 || l < 0)
				return nil;
			o[n++] = byte (h*16 + l);
			i += 2;
		} else
			o[n++] = b[i];
	}
	return string o[0:n];
}

escape(name: string): string
{
	r := "";
	b := array of byte name;
	for(i := 0; i < len b; i++) {
		c := int b[i];
		case c {
		'A' to 'Z' or 'a' to 'z' or '0' to '9' or '-' or '.' or '_' or '~' or '@' =>
			r[len r] = c;
		* =>
			r += sys->sprint("%%%.2X", c);
		}
	}
	return r;
}

hrefname(href: string): string
{
	p := urlpath(href);
	while(len p > 0 && p[len p - 1] == '/')
		p = p[0:len p - 1];
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			break;
	seg := p[i+1:];
	n := unescape(seg);
	if(n == nil || n == "." || n == "..")
		return nil;
	for(i = 0; i < len n; i++)
		if(n[i] == '/' || n[i] < ' ' || n[i] == 16r7f)
			return nil;
	return n;
}

inside(href, collpath: string): int
{
	p := unescape(urlpath(href));
	c := unescape(urlpath(collpath));
	if(p == nil || c == nil)
		return 0;
	if(len c == 0 || c[len c - 1] != '/')
		c += "/";
	if(len p <= len c || p[0:len c] != c)
		return 0;
	rest := p[len c:];
	if(len rest > 0 && rest[len rest - 1] == '/')
		rest = rest[0:len rest - 1];
	if(rest == nil)
		return 0;
	for(i := 0; i < len rest; i++)
		if(rest[i] == '/')
			return 0;
	return 1;
}
