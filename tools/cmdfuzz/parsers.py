#
# parsers.py -- the libraries that read what others wrote: json(2), xml(2),
# csv(2), sexprs(2), url, mailparse, rfc822(2), each through
# tests/parseprobe.b, which prints what the library made of its input.
#
# Good input is held to Python's own parser, or to the tree it was written
# from. The same input damaged must not kill the reader or hold it for ever;
# where Python's parser still takes it, the two must agree. A library may be
# laxer than its standard; what it takes that Python refuses is not looked at.
# What a library writes it must read back as the same: parseprobe checks that.
#

import json as pyjson
import math
import re
import urllib.parse
import xml.parsers.expat

from common import Case, kind, line, mutate, word

PROBE = "/dis/tests/parseprobe.dis "


def esc(s):
	return "".join(c if c.isascii() and c.isalnum() else "\\%x;" % ord(c) for c in s)


def unesc(s):
	return re.sub(r"\\([0-9a-f]+);", lambda m: chr(int(m.group(1), 16)), s)


COMPLAINT = re.compile(r"^(?:.*(?:read back as|not read back|refused$|still there|no progress|no end|the copy is|cannot write).*)$", re.M)


def out(x):
	return x.out.decode("utf-8", "replace")


def sound(x):
	"""what the probe itself complains of"""
	m = COMPLAINT.search(out(x))
	return m.group(0) if m else None


def lines(want, x, same=lambda a, b: a == b):
	w = sound(x)
	if w:
		return w
	got = out(x).split("\n")[:-1]
	for i, l in enumerate(want):
		if i >= len(got):
			return "line %d: ends, wants %r" % (i + 1, l)
		if not same(got[i], l):
			return "line %d: %r, wants %r" % (i + 1, got[i][:200], l[:200])
	return None if len(got) == len(want) else "more than wanted: %r" % got[len(want)][:200]


#
# json
#
def jnum(r):
	k = r.randrange(6)
	if k == 0:
		return str(r.choice([0, 1, -1, 10, 2 ** 31, -2 ** 31, 2 ** 63 - 1, -2 ** 63, 2 ** 63, 2 ** 64, -2 ** 63 - 1, 10 ** 30]))
	if k == 1:
		return str(r.randint(-10 ** r.randint(1, 25), 10 ** r.randint(1, 25)))
	if k == 2:
		return repr(r.uniform(-1000, 1000))
	if k == 3:
		return "%s%d.%d%s%s%d" % (r.choice(["", "-"]), r.randint(0, 9), r.randint(0, 99999), r.choice("eE"), r.choice(["", "+", "-"]), r.randint(0, 320))
	if k == 4:
		return "%de%d" % (r.randint(0, 99), r.randint(-20, 20))
	return "-0" + r.choice(["", ".0", "e0"])


def jstr(r):
	s = '"'
	for _ in range(r.randint(0, 8)):
		k = r.randrange(8)
		if k == 0:
			s += r.choice(['\\"', "\\\\", "\\/", "\\b", "\\f", "\\n", "\\r", "\\t"])
		elif k == 1:
			s += "\\u%04x" % r.choice([0, 9, 0x41, 0xe9, 0x2028, 0xfffd, 0xffff, r.randrange(0xd800), 0xd800, 0xdbff, 0xdc00, 0xdfff])
		elif k == 2:
			c = r.randrange(0x10000, 0x110000) - 0x10000
			s += "\\u%04X\\u%04x" % (0xd800 + (c >> 10), 0xdc00 + (c & 0x3ff))
		elif k == 3:
			s += r.choice("é日🚀\x7f\u2028 /")
		else:
			s += r.choice("abc 019{}[]:,'")
	return s + '"'


def jtext(r, d):
	ws = r.choice(["", "", " ", "\n\t", "\r\n"])
	k = r.randrange(7 if d else 4)
	if k == 0:
		return jnum(r)
	if k <= 2:
		return jstr(r)
	if k == 3:
		return r.choice(["true", "false", "null"])
	n = r.choice([0, 1, 2, 3, 5])
	if k == 4:
		return "[" + ws + ("," + ws).join(jtext(r, d - 1) + ws for _ in range(n)) + "]"
	return "{" + ws + ("," + ws).join(jstr(r) + ws + ":" + ws + jtext(r, d - 1) + ws for _ in range(n)) + "}"


def whole(s):
	# halves of a pair are one character, and half of one is none
	return s.encode("utf-16-le", "surrogatepass").decode("utf-16-le", "replace") if any(0xd800 <= ord(c) < 0xe000 for c in s) else s


def jdump(v, l):
	if isinstance(v, Pairs):
		l.append("{")
		for n, x in v.l:
			l.append("k " + esc(whole(n)))
			jdump(x, l)
		l.append("}")
	elif isinstance(v, list):
		l.append("[")
		for x in v:
			jdump(x, l)
		l.append("]")
	elif isinstance(v, str):
		l.append("s " + esc(whole(v)))
	elif v is None or isinstance(v, bool):
		l.append({None: "null", True: "true", False: "false"}[v])
	elif isinstance(v, int) and -2 ** 63 <= v < 2 ** 63:
		l.append("i %d" % v)
	else:
		l.append("r %r" % float(v))


class Pairs:
	def __init__(self, l):
		self.l = l


def pyload(s):
	def bad(x):
		raise ValueError(x)
	return pyjson.loads(s, object_pairs_hook=Pairs, parse_constant=bad)


def jsame(a, b):
	if a[:2] == b[:2] == "r ":
		x, y = float(a[2:].replace("Infinity", "inf")), float(b[2:])
		return x == y or math.isnan(x) and math.isnan(y)
	return a == b


def jcase(b):
	def check(x):
		try:
			v = pyload(b.decode())
		except (ValueError, RecursionError):
			return sound(x)
		l = []
		jdump(v, l)
		if any(re.search("^r -?inf", i) for i in l):
			return None
		return lines(l + ["end"], x, jsame)
	return Case(PROBE + "json", {"in": b}, ok=True, check=check)


@kind
def json(r):
	"""json(2) against Python's json, good and damaged"""
	b = jtext(r, r.randint(0, 5)).encode()
	return jcase(mutate(r, b) if r.random() < .5 else b)


#
# xml
#
def xname(r):
	return r.choice("abcxyz_é日") + "".join(r.choice("abc-_.09é") for _ in range(r.randint(0, 3)))


def xtext(r, q=""):
	s = ""
	for _ in range(r.randint(0, 6)):
		s += r.choice(["a", "b c", " ", "\n", "\t ", "é", "日", "🚀", "&amp;", "&lt;", "&gt;", "&quot;", "&apos;", "&#65;", "&#x1F680;", "&#xe9;", "'" if q != "'" else "", '"' if q != '"' else "", ">" if q else "", "--"])
	return s


def xelem(r, d):
	n = xname(r)
	s = "<" + n
	names = set()
	for _ in range(r.choice([0, 0, 1, 2, 3])):
		a = xname(r)
		if a in names:
			continue
		names.add(a)
		q = r.choice("'\"")
		s += r.choice([" ", "\n", "  "]) + a + r.choice(["=", "=", " = "]) + q + xtext(r, q) + q
	s += r.choice(["", "", " "])
	if r.random() < .25:
		return s + "/>"
	s += ">"
	for _ in range(r.randint(0, 4) if d else 0):
		k = r.randrange(8)
		if k < 3:
			s += xtext(r)
		elif k < 6:
			s += xelem(r, d - 1)
		elif k == 6:
			s += "<!--" + r.choice([" x ", "don't", '"', " <a> & ", "", "é", "- - "]) + "-->"
		else:
			s += r.choice(["<![CDATA[" + r.choice(["a", " <b>&amp; ", "it's", "]", "]]", '"', ""]) + "]]>", "<?p d?>", "<?p it's?>", "<?p?>"])
	return s + "</" + n + r.choice(["", "", " "]) + ">"


SP = " \t\r\n"


def squash(s):
	return re.sub("[%s]+" % SP, " ", s).strip(SP)


def expat(b):
	"""the document as events, or None if it is not XML or has a DTD"""
	ev = []
	p = xml.parsers.expat.ParserCreate("utf-8")
	p.ordered_attributes = True
	p.buffer_text = True

	def start(n, a):
		ev.append(["<", n, sorted((a[i], squash(a[i + 1])) for i in range(0, len(a), 2))])

	def nodtd(*a):
		raise ValueError("DTD")
	p.StartElementHandler = start
	p.EndElementHandler = lambda n: ev.append([">"])
	p.CharacterDataHandler = lambda s: ev.append(["t", s])
	p.ProcessingInstructionHandler = lambda n, d: ev.append(["?", n, squash(d)])
	p.StartDoctypeDeclHandler = nodtd
	try:
		p.Parse(b, True)
	except (xml.parsers.expat.ExpatError, ValueError, LookupError):
		return None
	return runs(ev)


def runs(ev):
	o = []
	for e in ev:
		if e[0] == "t" and o and o[-1][0] == "t":
			o[-1][1] += e[1]
		else:
			o.append(list(e))
	for e in o:
		if e[0] == "t":
			e[1] = squash(e[1])
	return [e for e in o if e != ["t", ""]]


def xevents(s):
	ev = []
	for l in s.split("\n")[:-1]:
		f = l.split(" ")
		if f[0] == "<":
			ev.append(["<", unesc(f[1]), []])
		elif f[0] == "a":
			if ev and ev[-1][0] == "<":
				ev[-1][2] = sorted(ev[-1][2] + [(unesc(f[1]), squash(unesc(f[2])))])
		elif f[0] == "t":
			ev.append(["t", " " * int(f[1]) + unesc(f[3]) + " " * int(f[2])])
		elif f[0] == "?":
			if unesc(f[1]) != "xml":
				ev.append(["?", unesc(f[1]), squash(unesc(f[2]))])
		elif f[0] in (">", "error", "end", "stylesheet"):
			ev.append(f)
	return runs(ev)


@kind
def xmldoc(r):
	"""xml(2) against expat, good and damaged"""
	s = r.choice(["", "", '<?xml version="1.0"?>', '<?xml version="1.0" encoding="utf-8"?>\n', "\ufeff", "<!-- it's -->\n"]) + xelem(r, r.randint(0, 4)) + r.choice(["", "\n", "<!-- x -->"])
	b = s.encode()
	if r.random() < .5:
		b = mutate(r, b)

	def check(x):
		w = sound(x)
		if w:
			return w
		try:
			b.decode()
		except ValueError:
			return None
		want = expat(b)
		if want is None or any(e[0] == "?" and e[1] == "xml-stylesheet" for e in want):
			return None
		got = xevents(out(x))
		want.append(["end"])
		for i, e in enumerate(want):
			if i >= len(got) or got[i] != e:
				return "event %d: %r, wants %r" % (i + 1, got[i] if i < len(got) else None, e)
		return None
	return Case(PROBE + r.choice(["xml", "xml", "xmlpre"]), {"in": b}, ok=True, check=check)


#
# csv
#
@kind
def csv(r):
	"""csv(2): what was written, by the rules of RFC 4180"""
	want, s = [], ""
	for _ in range(r.randint(1, 5)):
		fs = []
		for _ in range(r.randint(1, 4)):
			f = "".join(r.choice(["a", "b", " ", ",", '"', "\n", "é", "日", "'", "\\", "\t"]) for _ in range(r.randint(0, 6)))
			fs.append(f)
		want.append("l" + "".join(" =" + esc(f) for f in fs))
		s += ",".join('"' + f.replace('"', '""') + '"' if any(c in f for c in '",\n') or r.random() < .2 else f for f in fs) + r.choice(["\n", "\n", "\r\n"])
	b = s.encode()
	if r.random() < .4:
		return Case(PROBE + "csv", {"in": mutate(r, b)}, ok=True, check=sound)
	return Case(PROBE + "csv", {"in": b}, ok=True, check=lambda x: lines(want, x))


#
# sexprs
#
TOKEN = re.compile(rb"[-./_:*+=a-zA-Z][-./_:*+=a-zA-Z0-9]*\Z")


def sbytes(r, b):
	import base64
	k = r.randrange(6)
	if k == 0 and TOKEN.match(b):
		return b
	if k == 1:
		return b"|" + base64.b64encode(b) + b"|"
	if k == 2:
		return b"#" + b.hex().encode() + b"#"
	if k in (3, 4):
		o = b'"'
		for c in b:
			c = bytes([c])
			e = {b'"': b'\\"', b"\\": b"\\\\", b"\n": b"\\n", b"\r": b"\\r", b"\t": b"\\t", b"\b": b"\\b", b"\f": b"\\f", b"\v": b"\\v"}
			if c in e:
				o += e[c]
			elif c < b" " or r.random() < .1:
				o += r.choice([b"\\x%02x" % c[0], b"\\%03o" % c[0]])
			else:
				o += c
		return o + b'"'
	return b"%d:" % len(b) + b


def stree(r, d, l):
	ws = lambda: r.choice([b"", b" ", b"\n", b"\t "])
	if d and r.random() < .5:
		l.append("(")
		s = b"("
		for _ in range(r.randint(0, 4)):
			s += ws() + stree(r, d - 1, l) + b" "
		l.append(")")
		return s + ws() + b")"
	def val():
		return r.choice([word(r).encode(), word(r).encode(), r.randbytes(r.randint(0, 9)), b"", b"tag", "é日".encode(), b"1a", b"a b"])
	h = b""
	s = b""
	if r.random() < .15:
		h = r.choice([b"text", b"image/gif", b"a b"])
		s = b"[" + sbytes(r, h) + b"]"
	v = val()
	l.append("s %s/%s" % (h.hex(), v.hex()))
	return s + sbytes(r, v)


@kind
def sexprs(r):
	"""sexprs(2): the tree it was written from, in every form of sexprs(6)"""
	import base64
	want = []
	b = b""
	for _ in range(r.randint(1, 3)):
		t = stree(r, r.randint(0, 4), want) + b" "
		b += b"{" + base64.b64encode(t) + b"}" if r.random() < .1 else t
	if r.random() < .5:
		return Case(PROBE + "sexprs", {"in": mutate(r, b)}, ok=True, check=sound)
	return Case(PROBE + "sexprs", {"in": b}, ok=True, check=lambda x: lines(want + ["end"], x))


#
# url
#
def seg(r):
	return r.choice(["a", "b.c", "x-y", "..", ".", "%2f", "é", "a@b", "a:b", "~u", "", ""])


def host(r):
	return r.choice(["example.com", "EXAMPLE.com", "a", "127.0.0.1", "[::1]", "[2001:db8::1]", "é.fr", "", "a.b.", "localhost"])


def aurl(r):
	s = r.choice(["http:", "http:", "https:", "HTTP:", "ftp:", "file:", "", "mailto:", "x-y:", "javascript:"])
	auth = r.random() < .8
	if auth:
		s += "//" + r.choice(["", "", "u@", "u:p@", "u:p:q@", "a@b@", ":p@", "u:@"]) + host(r) + r.choice(["", "", ":80", ":", ":8080"])
	p = r.choice(["", "/", "//" if auth else "/", "///"]) + "/".join(seg(r) for _ in range(r.randint(0, 4)))
	if not auth and p[:2] == "//" and p[:3] != "///":
		p = "/" + p
	s += "/" + p if auth and p and p[0] != "/" else p
	s += r.choice(["", "", "?", "?q=1", "?a?b/c", "?x@y"]) + r.choice(["", "", "#", "#f", "#a#b", "#/x@y"])
	return s


def pick(l, k):
	m = re.search(" %s=(\\S*)" % k, l)
	return unesc(m.group(1)) if m else None


@kind
def url(r):
	"""appl/lib/url.b: the parts of a URL as Python's urlsplit has them, and written back the same"""
	us = [aurl(r) for _ in range(8)]
	if r.random() < .4:
		b = mutate(r, "\n".join(us).encode())
		return Case(PROBE + "url", {"in": b}, ok=True, check=sound)
	us = [u for u in us if u]

	def check(x):
		w = sound(x)
		if w:
			return w
		ls = [l for l in out(x).split("\n")[:-1]]
		if len(ls) != len(us):
			return "%d answers to %d" % (len(ls), len(us))
		for u, l in zip(us, ls):
			if not re.match("https?://", u, re.I):
				continue
			p = urllib.parse.urlsplit(u)
			if l == "none":
				return "%s refused" % u
			h = p.netloc.rpartition("@")[2]
			h = h[1:h.index("]")] if h[:1] == "[" else h.partition(":")[0]
			for k, v in (("h", h), ("q", p.query), ("x", p.fragment), ("f", p.path[1:]), ("o", "" if p.port is None else str(p.port))):
				if pick(l, k) != v:
					return "%s: %s is %r, wants %r" % (u, k, pick(l, k), v)
		return None
	return Case(PROBE + "url", {"in": "\n".join(us).encode()}, ok=True, check=check)


@kind
def urlabs(r):
	"""a reference made absolute: the scheme, host and path Python's urljoin gives"""
	def path(n):
		return "/".join(r.choice(["a", "b", "c.d", "e"]) for _ in range(r.randint(0, n)))
	base = r.choice(["http", "https"]) + "://" + r.choice(["h.com", "u:p@h.com:81", "[::1]"]) + "/" + path(3) + r.choice(["", "/"]) + r.choice(["", "?bq"])
	refs = []
	for _ in range(8):
		rel = "/".join(r.choice(["a", "b", "..", ".", "g.h"]) for _ in range(r.randint(1, 5)))
		refs.append(r.choice([rel, rel, "/" + path(2), "//o.org/" + path(2), "https://o.org/x", "?q", "#f", rel + "?q#f", "////evil/x", rel + "/"]))

	def check(x):
		w = sound(x)
		if w:
			return w
		ls = out(x).split("\n")[:-1]
		for u, l in zip(refs, ls):
			got = urllib.parse.urlsplit(unesc(l[4:]))
			want = urllib.parse.urlsplit(urllib.parse.urljoin(base, u))
			if (got.scheme, got.hostname, got.port) != (want.scheme, want.hostname, want.port):
				return "%s and %s: %s, wants %s" % (base, u, unesc(l[4:]), want.geturl())
			if u[:4] != "////" and ((got.path or "/") != (want.path or "/") or got.query != want.query):
				return "%s and %s: %s, wants %s" % (base, u, unesc(l[4:]), want.geturl())
		return None if len(ls) == len(refs) else "%d answers to %d" % (len(ls), len(refs))
	return Case(PROBE + "abs", {"in": "\n".join([base] + refs).encode()}, ok=True, check=check)


#
# mail
#
def message(r):
	"""headers as (name, [lines]) and a body"""
	hs = []
	for _ in range(r.randint(0, 6)):
		n = r.choice(["Subject", "subject", "From", "To", "Bcc", "BCC", "bcc", "X-Bcc", "Received", "Bcc-x"])
		v = [r.choice(["", " "]) + word(r) + r.choice(["", " " + word(r)])]
		for _ in range(r.choice([0, 0, 0, 1, 2])):
			v.append(r.choice([" ", "\t"]) + r.choice([word(r), "Bcc: x", ""]))
		hs.append((n, [i.replace("\r", "") for i in v]))
	return hs, r.choice(["", "body\n", "a\n\nb\n", "Bcc: not a header\n", "\n\nx"])


@kind
def mail(r):
	"""mailparse: fields found, joined and dropped (Bcc), the body found"""
	hs, body = message(r)
	nl = r.choice(["\n", "\r\n"])
	put = lambda hs: "".join(n + ":" + nl.join(v) + nl for n, v in hs)
	s = put(hs) + nl + body.replace("\n", nl)
	if r.random() < .4:
		return Case(PROBE + "mail", {"in": mutate(r, s.encode())}, ok=True, check=sound)

	def check(x):
		want = []
		if hs:
			want.append("body " + esc(body.replace("\n", nl)))
		for f in ("Subject", "From", "Bcc", "To"):
			v = [v for n, v in hs if n.lower() == f.lower()]
			want.append("%s %d =%s =%s" % (esc(f + ":"), len(v) > 0, esc(v[0][0].lstrip(" \t")) if v else "", esc(", ".join("".join(i) for i in v))))
		want.append("drop " + esc(put([h for h in hs if h[0].lower() != "bcc"]) + nl + body.replace("\n", nl)))
		w = sound(x)
		if w:
			return w
		got = out(x).split("\n")[:-1]
		if not hs:
			got = got[1:]
		return None if got == want else "%r, wants %r" % next((a, b) for a, b in zip(got + [None] * 9, want + [None]) if a != b)
	return Case(PROBE + "mail", {"in": s.encode()}, ok=True, check=check)


@kind
def addrs(r):
	"""mailparse: an address list's addresses, of names, comments and quotes"""
	l, want = [], []
	for _ in range(r.randint(0, 5)):
		a = r.choice(["a", "b.c", "x+y", "o'n"]) + "@" + r.choice(["h", "h.com"])
		want.append("=" + esc(a))
		l.append(r.choice([a, "<" + a + ">", "N M <" + a + ">", '"Doe, J" <' + a + ">", '"q\\"r, <z@z>" <' + a + ">", a + " (c, d)", "(x (y, z)) " + a, "é <" + a + ">", "N <" + a + "> (c <w@w>)", '"a>" <' + a + ">"]))
	s = r.choice([",", ", ", " , "]).join(l)
	if r.random() < .4:
		return Case(PROBE + "addrs", {"in": mutate(r, s.encode())}, ok=True, check=sound)
	return Case(PROBE + "addrs", {"in": s.encode()}, ok=True, check=lambda x: lines(want, x))


@kind
def rfc822(r):
	"""rfc822(2): headers read and their fields, good and damaged"""
	hs, body = message(r)
	hs += r.sample([("Content-Type", [' text/html; charset="utf-8"; x=y']), ("Accept", [" text/*;q=0.3, */*;q=0.5, a/b"]), ("Transfer-Encoding", [" chunked, gzip;q=1"]),
		("Date", [" Sun, 06 Nov 1994 08:49:37 GMT"]), ("X", [' (a (b) \\) c) "q\\"r" <x>'])], r.randint(0, 3))
	nl = r.choice(["\n", "\r\n"])
	s = "".join(n + ":" + nl.join(v) + nl for n, v in hs) + nl + body
	if r.random() < .6:
		return Case(PROBE + "rfc822", {"in": mutate(r, s.encode())}, ok=True)

	def check(x):
		want = ["h " + esc(n.lower()) + " " + esc(" ".join([v[0]] + [i[1:] for i in v[1:]]) + "\n") for n, v in hs]
		# the empty line that ends them is one with no name
		got = [l for l in out(x).split("\n")[:-1] if l != "h  \\a;"]
		return None if got == want else "%r, wants %r" % next(((a, b) for a, b in zip(got + [None] * 9, want + [None]) if a != b), (got, want))
	return Case(PROBE + "rfc822", {"in": s.encode()}, ok=True, check=check)


@kind
def bigparse(r):
	"""input made to be slow or deep, for every one of them: an answer in time"""
	n = r.choice([1000, 30000, 200000])
	k, a, b, c = r.choice([
		("json", "", "[", ""), ("json", "", '{"a":', ""), ("json", '"', "\\u0041", '"'), ("json", "[", "1,", "1]"), ("json", "", "9", ""), ("json", "{", '"a":1,', '"b":2}'),
		("xml", "", "<a>", ""), ("xml", "<a b='", "&amp;", "'/>"), ("xml", "<a b='", "&", "'/>"), ("xml", "<a>", "&", "</a>"), ("xml", "<a>", "&amp;", "</a>"),
		("xmlpre", "<pre>", "&lt;", "</pre>"), ("xml", "<!--", "- ", "-->"), ("xml", "<a", " b=''", "/>"), ("xml", "", "</a>", ""), ("xml", "<a>", "<b/>", "</a>"), ("xml", "<", "a", "/>"),
		("csv", "", 'a"', ""), ("csv", "", ",", ""), ("csv", '"', '""', '"'),
		("sexprs", "", "(", ""), ("sexprs", "(", "a ", ")"), ("sexprs", '"', "\\n", '"'), ("sexprs", "", "[", ""), ("sexprs", "", "()", ""), ("sexprs", "", "9", ":"),
		("url", "http://h/", "../", ""), ("url", "http://", "a@", "h/"), ("url", "", "/", ""),
		("mail", "", "Bcc: x\n", "\n"), ("mail", "To: a\n", " b\n", "\n"), ("mail", "", "\n", ""),
		("addrs", "", "a@b,", ""), ("addrs", "", "(", ""), ("addrs", '"', "\\", ""),
		("rfc822", "", "a: b\n", "\n"), ("rfc822", "a: ", "(", "\n"), ("rfc822", "a: ", "b,", "\n"), ("rfc822", "a:", ";", "\n")])
	if k == "url" and n > 30000:
		n = 30000
	return Case(PROBE + k, {"in": (a + b * n + c).encode()}, ok=True)
