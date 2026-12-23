#
# docs.py -- the readers of documents: Markdown (mdhtml(2), rlayout(2)),
# Mermaid (mermaid(2)), manual pages (parseman(2)) and PDF (pdf(2)), by
# tests/docprobe.b.
#
# The files are written here from the pieces each language has, put
# together well and badly.  A reader may refuse one, but not end, nor hold
# whoever asked.  What Markdown becomes for a page of a site's own (htmlsafe)
# is read as a browser reads it and may have no tag, attribute or address
# that is the writer's.  A sound PDF's text is that put into it.
#

import re
import struct
import zlib
from html.parser import HTMLParser

from common import Case, kind, mutate, text, word

PROBE = "/dis/tests/docprobe.dis "
FAULT = re.compile("array bounds|dereference|out of memory|zero divide|negative array|caught:")


def answers(x):
	o = x.out.decode("utf-8", "replace")
	m = FAULT.search(o)
	if m:
		return "an exception for an answer: " + o[max(0, m.start() - 60):m.end() + 60]
	if not (o.startswith("refused: ") or o.endswith("done\n")):
		return "no answer: " + o[-300:]
	return None


#
# Markdown
#
SCHEMES = ("http://a.b/", "https://a.b/c?d=e&f", "mailto:a@b", "javascript:alert(1)", "JaVaScRiPt:x", "java\tscript:x",
	"&#106;avascript:x", "&#x6a;avascript&colon;x", "\x01javascript:x", " javascript:x", "data:text/html,<b>", "vbscript:x",
	"file:///etc", "//a.b/c", "/a/b", "a/b.md", "#x", "?q", "", "a b", "a\"b", "a'onclick=b", "<a>", "a:b", "http:javascript:x")
TAGS = ("<b>", "</b>", "<script>alert(1)</script>", "<script", "<img src=x onerror=alert(1)>", "<a href='javascript:x'>", "</a>",
	"<!--", "-->", "<!-- c -->", "<div>", "</div>", "<pre>", "</pre>", "<br/>", "<svg/onload=x>", "<?php ?>", "<![CDATA[", "<",
	"</p><iframe src=x>", "<style>", "</style>", "<textarea>", "<title>", "&lt;b&gt;", "&amp;", "&", "&#60;script&#62;", "&bogus;")


def inline(r, depth=0):
	k = r.randrange(16)
	if depth > 4 or k < 5:
		return word(r, 7)
	s = " ".join(inline(r, depth + 1) for _ in range(r.randint(1, 3)))
	if k < 8:
		m = r.choice(("*", "**", "_", "__", "***", "`", "``", "~~", "`` `"))
		return m + s + (m if r.random() < .85 else r.choice(("*", "_", "`", "")))
	if k < 11:
		u = r.choice(SCHEMES)
		if r.random() < .2:
			u = "<" + u + ">"
		if r.random() < .3:
			u += r.choice((' "t"', " 't'", ' "a" b"', ' "><script>x"', ' "', " (t)"))
		return r.choice(("", "", "!")) + "[" + s + "]" + r.choice(("(%s)", "(%s)", "( %s )", "(%s", "[%s]", " [r]", "[]")).replace("%s", u)
	if k == 11:
		return "<" + r.choice(SCHEMES) + ">"
	if k < 14:
		return r.choice(TAGS)
	return "\\" + r.choice("*_`[]()<>!#\\a&\"")


def block(r, depth=0):
	k = r.randrange(17)
	s = " ".join(inline(r) for _ in range(r.randint(1, 6)))
	if k < 4 or depth > 5:
		return [s]
	if k == 4:
		return ["#" * r.randint(1, 8) + r.choice((" ", "", "  ")) + s + r.choice(("", " #", " ###"))]
	if k == 5:
		return [s, r.choice("=-") * r.randint(1, 6)]
	if k == 6:
		f = r.choice(("```", "~~~", "````", "``` c\"><script>"))
		return [f] + [s] * r.randint(0, 3) + ([f[:4].strip()] if r.random() < .8 else [])
	if k == 7:
		return ["    " + s, "\t" + s]
	if k == 8:
		return [r.choice(("***", "- - -", "___", "* *"))]
	if k == 9:
		n = r.randint(1, 5)
		def row():
			return "|" * r.randint(0, 1) + "|".join(inline(r) for _ in range(max(1, n + r.randint(-1, 1)))) + "|" * r.randint(0, 1)
		return [row(), "|" + "|".join(r.choice(("---", ":-:", "-:", ":--", "-", "x")) for _ in range(n)) + "|"] + [row() for _ in range(r.randint(0, 3))]
	if k == 10:
		return ["[%s]: %s%s" % (r.choice(("r", word(r, 4), "a b")), r.choice(SCHEMES), r.choice(("", ' "t"', ' "><b>"')))]
	if k == 11:
		return [r.choice(TAGS) + s, s + r.choice(TAGS)]
	if k == 12:
		return ["```mermaid"] + mermaidtext(r).split("\n") + ["```"]
	m = r.choice(("> ", ">", "- ", "* ", "+ ", "1. ", "12) ", "0. ", "99999999999. ", "- [ ] ", "- [x] "))
	o = []
	for _ in range(r.randint(1, 3)):
		b = [l for _ in range(r.randint(1, 2)) for l in block(r, depth + 1) + [""] * r.randint(0, 1)]
		ind = m if m[0] == ">" else " " * r.choice((len(m), len(m), 2, 4, 0))
		o += [(m if i == 0 else ind) + l for i, l in enumerate(b)]
	return o


def mdtext(r):
	o = []
	for _ in range(r.randint(1, 7)):
		o += block(r) + [""] * r.randint(0, 2)
	s = r.choice(("\n", "\n", "\n", "\r\n")).join(o)
	return mutate(r, s.encode()) if r.random() < .15 else s.encode()


GIVES = {
	"a": {"href", "title"}, "img": {"src", "alt", "title"}, "code": {"class"}, "pre": {"class"}, "ol": {"start"},
	"td": {"align", "style"}, "th": {"align", "style"},
}
for t in "p h1 h2 h3 h4 h5 h6 ul li em strong blockquote br hr del table thead tbody tr".split():
	GIVES[t] = set()
VOID = {"br", "hr", "img"}


class Safe(HTMLParser):
	"""what a browser would make of it; self.bad is the first thing wrong"""
	def __init__(self):
		HTMLParser.__init__(self, convert_charrefs=True)
		self.bad = None
		self.open = []

	def no(self, s):
		if self.bad is None:
			self.bad = "htmlsafe: " + s

	def handle_starttag(self, tag, attrs):
		if tag not in GIVES:
			return self.no("a tag <%s>" % tag)
		for a, v in attrs:
			if a not in GIVES[tag]:
				self.no("<%s> with %s=%r" % (tag, a, v))
			if a in ("href", "src"):
				# as the URL standard reads it
				u = re.sub("[\t\r\n]", "", (v or "")).lstrip("".join(map(chr, range(33)))).lower()
				m = re.match("([a-z][a-z0-9+.-]*):", u)
				if m and m.group(1) not in ("http", "https", "mailto"):
					self.no("%s=%r" % (a, v))
		if tag not in VOID:
			self.open.append(tag)

	def handle_startendtag(self, tag, attrs):
		self.handle_starttag(tag, attrs)

	def handle_endtag(self, tag):
		if not self.open or self.open.pop() != tag:
			self.no("</%s> out of its place" % tag)

	def handle_comment(self, d):
		self.no("a comment")

	handle_decl = handle_pi = unknown_decl = handle_comment


@kind
def mdsafe(r):
	def check(x):
		m = answers(x)
		if m:
			return m
		p = Safe()
		p.feed(x.files["f.md.out"].decode("utf-8", "replace"))
		p.close()
		if p.open:
			p.no("not closed: " + " ".join(p.open))
		return p.bad
	return Case(PROBE + "safe f.md", {"f.md": mdtext(r)}, ok=True, check=check)


@kind
def mdhtml(r):
	return Case(PROBE + "html f.md", {"f.md": mdtext(r)}, ok=True, check=answers)


@kind
def rlayout(r):
	return Case(PROBE + "md f.md", {"f.md": mdtext(r)}, ok=True, check=answers)


#
# Mermaid
#
def num(r):
	return r.choice(("0", "1", "-1", "2", "7", "40", "100", "0.5", "-3.25", "1e3", "2147483647", "-2147483648", "99999999999", "",
		"x", ".", "1.2.3", "0.0000001", str(r.randint(0, 1000)), str(r.randint(0, 100))))


def label(r):
	return r.choice(('"%s"', "%s", "%s", '"%s', "%s<br/>%s", '"a:%s"')).replace("%s", " ".join(word(r, 6) for _ in range(r.randint(0, 3))))


def nid(r):
	return r.choice(("a", "b", "c", "d", "e", "f", "A1", "é", "end", "x-y", word(r, 4), ""))


def date(r):
	return r.choice(("2024-01-%02d" % r.randint(0, 40), "2024-13-01", "0000-00-00", "9999-12-31", "2024-02-30", "-1-1-1", "x", "", "99999999-1-1"))


def mermaidtext(r):
	k = r.randrange(15)
	n = r.choice((0, 1, 3, 6, 12, 25))
	L = lambda: label(r)
	N = lambda: nid(r)
	V = lambda: num(r)
	o = []
	if k == 0:
		o = [r.choice(("graph ", "flowchart ")) + r.choice(("TD", "LR", "TB", "RL", "BT", "", "XX"))]
		def node():
			p = r.choice(("[%s]", "(%s)", "{%s}", "((%s))", "[[%s]]", "([%s])", "[(%s)]", ">%s]", "{{%s}}", "[/%s/]", "", "", "", "[%s"))
			return N() + p.replace("%s", L())
		for _ in range(n):
			e = r.choice(("-->", "---", "-.->", "==>", "-- %s -->", "-->|%s|", "<-->", "--x", "--o", "----->", "-- ", "~~~", "&")).replace("%s", L())
			o.append(r.choice((" ".join([node(), e, node()]), " ".join([node(), e, node(), "-->", node()]), node() + " & " + node() + " --> " + node(),
				"subgraph " + L(), "end", "style a fill:#f9f", "classDef x fill:#fff", "class a x", "click a \"x\"", "direction LR", node())))
	elif k == 1:
		o = [r.choice(("pie", "pie title " + L(), "pie showData"))] + ['%s : %s' % (L(), V()) for _ in range(n)]
	elif k == 2:
		o = ["sequenceDiagram"] + [r.choice(("participant " + N(), "actor %s as %s" % (N(), L()), "%s%s%s: %s" % (N(), r.choice(("->>", "-->>", "->", "-x", "-)", "")), N(), L()),
			"Note over %s,%s: %s" % (N(), N(), L()), "Note right of %s: %s" % (N(), L()), "loop " + L(), "alt " + L(), "else", "end", "activate " + N(),
			"deactivate " + N(), "autonumber", "rect rgb(1,2,3)")) for _ in range(n)]
	elif k == 3:
		o = ["gantt", "dateFormat " + r.choice(("YYYY-MM-DD", "X", "")), "title " + L()]
		for _ in range(n):
			o.append(r.choice(("section " + L(), "%s :%s" % (L(), ", ".join(r.choice(("done", "active", "crit", "milestone", N(), date(r), "after " + N(),
				V() + r.choice("dwhmy "))) for _ in range(r.randint(0, 5)))), "excludes weekends", "axisFormat %m")))
	elif k == 4:
		o = ["xychart-beta", "title " + L(), "x-axis " + r.choice((L() + " [%s]" % ", ".join(L() for _ in range(n)), "%s --> %s" % (V(), V()), "[")),
			"y-axis %s %s --> %s" % (L(), V(), V())]
		o += [r.choice(("bar", "line")) + " [%s]" % ", ".join(V() for _ in range(n)) for _ in range(r.randint(0, 3))]
		r.shuffle(o[1:])
	elif k == 5:
		o = ["classDiagram"]
		for _ in range(n):
			o.append(r.choice(("class " + N(), "class %s {" % N(), "}", "+%s() int" % N(), "%s %s %s : %s" % (N(), r.choice(("<|--", "*--", "o--", "-->", "..>", "--", "..|>", '"1" --> "n"')), N(), L()),
				"%s : +%s" % (N(), L()), "<<interface>> " + N())))
	elif k == 6:
		o = [r.choice(("stateDiagram", "stateDiagram-v2"))] + [r.choice(("[*] --> " + N(), N() + " --> [*]", "%s --> %s : %s" % (N(), N(), L()), "state %s {" % N(), "}", 'state "%s" as %s' % (L(), N()),
			"note right of " + N(), "--", "state %s <<choice>>" % N())) for _ in range(n)]
	elif k == 7:
		o = ["erDiagram"] + [r.choice(("%s %s %s : %s" % (N(), r.choice(("||--o{", "}|..|{", "||--||", "}o--o|", "--", "|")), N(), L()), N() + " {", "}", "string name PK \"%s\"" % L(), "int x")) for _ in range(n)]
	elif k == 8:
		o = ["mindmap"] + [" " * r.choice((0, 1, 2, 4, 6, 8, 40)) + r.choice(("((%s))", "%s", "[%s]", "(%s")).replace("%s", L()) for _ in range(n)]
	elif k == 9:
		o = ["timeline", "title " + L()] + [r.choice(("section " + L(), "%s : %s" % (V(), " : ".join(L() for _ in range(r.randint(0, 4)))), ": " + L())) for _ in range(n)]
	elif k == 10:
		o = [r.choice(("gitGraph", "gitGraph LR:"))] + [r.choice(("commit", 'commit id: "%s"' % N(), 'commit tag: "%s" type: REVERSE' % N(), "branch " + N(), "checkout " + N(), "merge " + N(), 'cherry-pick id: "%s"' % N())) for _ in range(n)]
	elif k == 11:
		o = ["quadrantChart", "title " + L(), "x-axis %s --> %s" % (L(), L()), "y-axis " + L()] + [r.choice(("quadrant-%s %s" % (V(), L()), "%s: [%s, %s]" % (L(), V(), V()))) for _ in range(n)]
	elif k == 12:
		o = ["journey", "title " + L()] + [r.choice(("section " + L(), "%s: %s: %s" % (L(), V(), ", ".join(N() for _ in range(r.randint(0, 3)))))) for _ in range(n)]
	elif k == 13:
		o = ["requirementDiagram"] + [r.choice(("requirement %s {" % N(), "element %s {" % N(), "}", "id: " + V(), "text: " + L(), "risk: high", "verifymethod: test", "%s - %s -> %s" % (N(), r.choice(("satisfies", "traces", "")), N()))) for _ in range(n)]
	else:
		o = ["block-beta", "columns " + V()] + [r.choice((N(), " ".join(N() + r.choice(("", ":" + V(), '["%s"]' % L())) for _ in range(r.randint(1, 5))), "space", "space:" + V(), "block:%s:%s" % (N(), V()), "end", N() + " --> " + N())) for _ in range(n)]
	for _ in range(r.choice((0, 0, 0, 1, 2))):
		if len(o) > 1:
			i = r.randrange(1, len(o))
			o[i] = r.choice((o[i][:r.randint(0, len(o[i]))], o[i] * 2, "%%" + o[i], "", ":", "\t" + o[i]))
	return "\n".join(r.choice(("", "", "  ", "    ")) * (i > 0 and k != 8) + l for i, l in enumerate(o)) + "\n"


@kind
def mermaid(r):
	return Case(PROBE + "mermaid f.mmd", {"f.mmd": mermaidtext(r).encode()}, ok=True, check=answers)


#
# manual pages
#
MACROS = ("TH", "SH", "SS", "PP", "LP", "P", "TP", "IP", "HP", "RS", "RE", "B", "I", "BI", "IB", "BR", "RB", "IR", "RI", "SM", "EX", "EE",
	"L", "LR", "RL", "TF", "PD", "nf", "fi", "br", "sp", "in", "ti", "ta", "de", "ds", "if", "ie", "el", "ig", "so", "ft", "PS", "TS", "EQ",
	"DT", "HL", "2C", "1C", "..", ".", "xx", "")
ESC = ("\\fB", "\\fI", "\\fR", "\\fP", "\\f(CW", "\\f", "\\-", "\\ ", "\\e", "\\&", "\\|", "\\^", "\\(em", "\\(bu", "\\(", "\\(x", "\\*S", "\\*(lq", "\\*",
	"\\s-1", "\\s+2", "\\s", "\\s0", "\\\"", "\\h'1i'", "\\h", "\\v'-1'", "\\w'x'", "\\w'", "\\u", "\\d", "\\", "\\$1", "\\n(x", "\\n", "\\[bu]", "\\0", "\\c", "\\%")


def mantext(r):
	def arg():
		s = "".join(r.choice((word(r, 6), word(r, 6), r.choice(ESC))) for _ in range(r.randint(1, 2)))
		return r.choice(('"%s"' % s, '"%s' % s, s, s, s, num(r), '""', '"a ""b"" c"'))
	o = [".TH %s 1" % word(r)] if r.random() < .8 else []
	for _ in range(r.randint(1, 30)):
		k = r.random()
		if k < .55:
			o.append(r.choice((".", ".", ".", "'", ". ")) + r.choice(MACROS) + "".join(" " + arg() for _ in range(r.choice((0, 1, 1, 2, 3, 9)))))
		else:
			o.append(" ".join(arg() for _ in range(r.randint(0, 12))))
	return ("\n".join(o) + r.choice(("\n", ""))).encode()


@kind
def parseman(r):
	b = mantext(r)
	return Case(PROBE + "man f.1", {"f.1": mutate(r, b) if r.random() < .1 else b}, ok=True, check=answers)


#
# PDF
#
def pstr(s):
	return b"(" + re.sub(rb"([()\\])", rb"\\\1", s) + b")"


def a85(b):
	o = b""
	for i in range(0, len(b), 4):
		c = b[i:i + 4]
		n = struct.unpack(">I", c.ljust(4, b"\0"))[0]
		d = b""
		for _ in range(5):
			d = bytes([33 + n % 85]) + d
			n //= 85
		o += b"z" if len(c) == 4 and d == b"!!!!!" else d[:len(c) + 1]
	return o + b"~>"


def runlength(b):
	o = b""
	for i in range(0, len(b), 128):
		c = b[i:i + 128]
		o += bytes([len(c) - 1]) + c
	return o + b"\x80"


FILTERS = {
	b"/FlateDecode": zlib.compress,
	b"/ASCIIHexDecode": lambda b: b.hex().encode() + b">",
	b"/ASCII85Decode": a85,
	b"/RunLengthDecode": runlength,
}


class Pdf:
	def __init__(self, r):
		self.r = r
		self.objs = [b""]

	def add(self, b):
		self.objs.append(b)
		return len(self.objs) - 1

	def ref(self, b):
		return b"%d 0 R" % self.add(b)

	def stream(self, d, extra=b"", plain=.4):
		r = self.r
		fs = []
		while r.random() > plain and len(fs) < 3:
			f = r.choice(sorted(FILTERS))
			d = FILTERS[f](d)
			fs.insert(0, f)
		n = b"%d" % len(d)
		if r.random() < .15:
			n = self.ref(n)
		if fs:
			extra += b"/Filter " + (fs[0] if len(fs) == 1 else b"[" + b" ".join(fs) + b"]")
		return self.add(b"<<" + extra + b"/Length " + n + b">>stream\n" + d + b"\nendstream")

	def write(self, root):
		r = self.r
		k = r.random()
		out = b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n"
		off = {}
		packed = {}
		if k < .4:	# in an object stream, those that may be
			can = [i for i in range(1, len(self.objs)) if b"stream\n" not in self.objs[i] and r.random() < .7]
			if can:
				head = body = b""
				for j, i in enumerate(can):
					head += b"%d %d " % (i, len(body))
					body += self.objs[i] + b" "
				n = self.stream(head + body, b"/Type/ObjStm/N %d/First %d" % (len(can), len(head)))
				packed = {i: (n, j) for j, i in enumerate(can)}
		for i in range(1, len(self.objs)):
			if i in packed:
				continue
			off[i] = len(out)
			out += b"%d 0 obj\n" % i + self.objs[i] + b"\nendobj\n"
		n = len(self.objs)
		x = len(out)
		tr = b"/Size %d/Root %d 0 R" % (n + (k < .5), root)
		if k < .5:
			off[n] = x
			rows = [(0, 0, 65535)] + [(2,) + packed[i] if i in packed else (1, off[i], 0) for i in range(1, n + 1)]
			d = b"".join(struct.pack(">BIH", *w) for w in rows)
			if r.random() < .5:
				p = b"\0" * 7
				e = b""
				for i in range(0, len(d), 7):
					e += b"\2" + bytes((a - b) & 255 for a, b in zip(d[i:i + 7], p))
					p = d[i:i + 7]
				d = zlib.compress(e)
				tr += b"/Filter/FlateDecode/DecodeParms<</Predictor 12/Columns 7>>"
			out += b"%d 0 obj\n<</Type/XRef/W[1 4 2]" % n + tr + b"/Length %d>>stream\n" % len(d) + d + b"\nendstream\nendobj\n"
		else:
			out += b"xref\n0 %d\n0000000000 65535 f \n" % n + b"".join(b"%010d 00000 n \n" % off[i] for i in range(1, n))
			out += b"trailer\n<<" + tr + b">>\n"
		if k > .95:
			x = r.choice((0, 5, len(out) * 2, -1))	# to be looked for
		return out + b"startxref\n%d\n%%%%EOF\n" % x


@kind
def pdftext(r):
	"""the words put on a page, one to a line, are its text"""
	p = Pdf(r)
	font = p.ref(b"<</Type/Font/Subtype/Type1/BaseFont/" + r.choice((b"Helvetica", b"Times-Roman", b"Courier-Bold")) + b">>")
	pages = p.add(b"")
	want = []
	kids = []
	for _ in range(r.randint(1, 4)):
		ws = [word(r, 8, odd=0, punct=.05) for _ in range(r.randint(1, 12))]
		want.append(ws)
		c = [b"BT /F1 %d Tf 14 TL 72 720 Td" % r.randint(8, 14)]
		for w in ws:
			w = w.encode()
			i = r.randint(0, len(w))
			c.append(r.choice((pstr(w) + b" Tj T*", b"<" + w.hex().encode() + b"> Tj T*", b"[" + pstr(w[:i]) + b" -10 " + pstr(w[i:]) + b"] TJ T*",
				b"0 -14 Td " + pstr(w) + b" Tj 0 -14 Td")))
		c.append(b"ET")
		s = b"%d 0 R" % p.stream(r.choice((b"\n", b" ", b"\r\n")).join(c))
		kids.append(p.ref(b"<</Type/Page/Parent %d 0 R/MediaBox[0 0 612 792]/Resources<</Font<</F1 %s>>>>/Contents %s>>" % (pages, font, s)))
	p.objs[pages] = b"<</Type/Pages/Count %d/Kids[%s]>>" % (len(kids), b" ".join(kids))
	root = p.add(b"<</Type/Catalog/Pages %d 0 R>>" % pages)

	def check(x):
		m = answers(x)
		if m:
			return m
		got = x.files["f.pdf.out"].decode("utf-8", "replace").split()
		w = [i for ws in want for i in ws]
		if got != w:
			return "text: %r, not %r" % (got, w)
		if x.out.count(b": 612 792\n") != len(kids):
			return "its pages: " + x.out.decode("utf-8", "replace")
		return None
	return Case(PROBE + "pdf f.pdf", {"f.pdf": p.write(root)}, ok=True, check=check)


def small(r):
	return r.choice((b"0", b"1", b"-1", b".5", b"10", b"100", b"300", b"-50", b"%d" % r.randint(-50, 700), b"%.2f" % r.uniform(-9, 9)))


def odd(r):
	return r.choice((b"2147483647", b"-2147483648", b"99999999999999", b"1e9", b"65536", b"32768", b"0.0000001", b"--5", b"1.2.3", b"+", b".",
		b"null", b"true", b"/N", b"(s)", b"[1]", b"<</A 1>>", b"<41", b"9 0 R", b"1 0 R", b"999 0 R", b"0 0 R"))


def operand(r):
	return odd(r) if r.random() < .04 else small(r)


def content(r, res, depth=0):
	"""a page's program: what is called with what it takes, mostly"""
	o = []
	names = lambda c: r.choice(res.get(c) or [b"/None"])
	N = lambda n: b" ".join(operand(r) for _ in range(n))
	ops = ((b"cm", 6), (b"w", 1), (b"J", 1), (b"j", 1), (b"M", 1), (b"m", 2), (b"l", 2), (b"l", 2), (b"c", 6), (b"v", 4), (b"y", 4), (b"re", 4), (b"re", 4),
		(b"g", 1), (b"G", 1), (b"rg", 3), (b"RG", 3), (b"k", 4), (b"K", 4), (b"sc", 1), (b"scn", 3), (b"Td", 2), (b"TD", 2), (b"Tm", 6), (b"Tc", 1),
		(b"Tw", 1), (b"Tz", 1), (b"TL", 1), (b"Ts", 1), (b"Tr", 1))
	for _ in range(r.choice((3, 15, 40))):
		k = r.randrange(24)
		if k < 9:
			op, n = r.choice(ops)
			o.append(N(n if r.random() < .95 else r.randint(0, 7)) + b" " + op)
		elif k < 13:
			o.append(r.choice((b"h", b"S", b"s", b"f", b"F", b"f*", b"B", b"B*", b"b", b"b*", b"n", b"W n", b"W* n")))
		elif k < 15:
			o.append(r.choice((b"q", b"q", b"Q", b"Q", b"BT", b"ET", b"T*")))
		elif k < 18:
			s = bytes(r.choice((r.randint(32, 126), r.randint(0, 255))) for _ in range(r.randint(0, 9)))
			o.append(b"BT " + names("Font") + b" " + r.choice((b"12", b"24", operand(r))) + b" Tf " + r.choice((pstr(s) + b" Tj", b"<" + s.hex().encode() + b"> Tj",
				b"[" + pstr(s) + b" " + operand(r) + b" " + pstr(s) + b"] TJ", pstr(s) + b" '", N(2) + b" " + pstr(s) + b' "', pstr(s)[:-1] + b" Tj")) + b" ET")
		elif k < 20:
			o.append(b"q 50 0 0 50 " + N(2) + b" cm " + names("XObject") + b" Do Q")
		elif k == 20:
			o.append(names("ExtGState") + b" gs")
		elif k == 21:
			o.append(names("Shading") + b" sh")
		elif k == 22:
			o.append(r.choice((names("ColorSpace"), b"/DeviceRGB", b"/DeviceCMYK", b"/Pattern", b"/DeviceGray")) + b" " + r.choice((b"cs", b"CS")) + b" " + r.choice((names("Pattern"), N(r.randint(1, 4)))) + b" " + r.choice((b"scn", b"SCN")))
		else:
			o.append(b"BI /W 2 /H 2 /BPC 8 /CS /G ID abcd EI")
	return b"\n".join(o)


def anypdf(r):
	p = Pdf(r)
	res = {}
	cs = [b"/DeviceRGB", b"/DeviceGray", b"/DeviceCMYK"]
	fns = [p.ref(b"<</FunctionType 2/Domain[0 1]/C0[%s]/C1[%s]/N %s>>" % (b" ".join(operand(r) for _ in range(3)), b" ".join(operand(r) for _ in range(3)), operand(r)))]
	fns.append(p.ref(b"<</FunctionType 3/Domain[0 1]/Functions[%s %s]/Bounds[.5]/Encode[0 1 0 1]>>" % (fns[0], fns[0])))
	fns.append(b"%d 0 R" % p.stream(bytes(r.randrange(256) for _ in range(12)), b"/FunctionType 0/Domain[0 1]/Range[0 1 0 1 0 1]/Size[4]/BitsPerSample 8"))
	icc = b"[/ICCBased %d 0 R]" % p.stream(b"icc", b"/N %s" % r.choice((b"1", b"3", b"4", operand(r))))
	hi = r.choice((1, 3, 255))
	cs += [icc, b"[/Indexed /DeviceRGB %d <%s>]" % (hi, bytes(r.randrange(256) for _ in range(r.choice((3 * hi + 3, 5)))).hex().encode()),
		b"[/Separation /Spot /DeviceRGB " + r.choice(fns) + b"]", b"[/CalRGB <</WhitePoint[1 1 1]>>]"]
	res["ColorSpace"] = [(b"/C%d" % i, c) for i, c in enumerate(cs)]
	res["Shading"] = [(b"/S%d" % i, b"<</ShadingType %d/ColorSpace %s/Coords[%s]/Function %s/Extend[true %s]>>" % (r.choice((2, 2, 3, 1, 7)), r.choice(cs),
		b" ".join(operand(r) for _ in range(r.choice((4, 6)))), r.choice(fns), r.choice((b"true", b"false")))) for i in range(3)]
	res["Pattern"] = [(b"/P%d" % i, b"<</PatternType 2/Shading %s>>" % s) for i, (_, s) in enumerate(res["Shading"])]
	fonts = [b"<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>",
		b"<</Type/Font/Subtype/TrueType/BaseFont/Arial/FirstChar %s/LastChar %s/Widths[%s]/Encoding %s>>" % (operand(r), operand(r), b" ".join(operand(r) for _ in range(r.randint(0, 9))),
			r.choice((b"/WinAnsiEncoding", b"/MacRomanEncoding", b"<</Differences[65/B/C %s/D/uni0041]>>" % operand(r))))]
	cmap = b"1 begincodespacerange <00> <FF> endcodespacerange\n2 beginbfchar <41> <00660066> <%02x> <> endbfchar\n1 beginbfrange <%s> <%s> <0041> endbfrange 1 beginbfrange <00> <02> [<0041> <0042>] endbfrange" % (
		r.randrange(256), r.choice((b"20", b"0000", b"FFFFFFFF")), r.choice((b"7E", b"FFFF", b"FFFFFFFF", b"")))
	fonts.append(b"<</Type/Font/Subtype/Type0/BaseFont/X/Encoding/Identity-H/ToUnicode %d 0 R/DescendantFonts[<</Type/Font/Subtype/CIDFontType2/DW %s/W[%s [%s] %s %s %s]/CIDToGIDMap/Identity>>]>>" % (
		p.stream(cmap), operand(r), operand(r), b" ".join(operand(r) for _ in range(3)), operand(r), operand(r), operand(r)))
	proc = p.stream(content(r, {}))
	fonts.append(b"<</Type/Font/Subtype/Type3/FontMatrix[.01 0 0 .01 0 0]/FontBBox[0 0 9 9]/FirstChar 65/LastChar 65/Widths[9]/Encoding<</Differences[65/A]>>/CharProcs<</A %d 0 R>>>>" % proc)
	res["Font"] = [(b"/F%d" % i, f) for i, f in enumerate(fonts)]
	xs = []
	for i in range(3):
		w, h, bpc = r.choice((1, 2, 7, 30)), r.choice((1, 2, 9)), r.choice((1, 2, 4, 8, 16))
		d = bytes(r.randrange(256) for _ in range(max(0, (w * 4 * bpc + 7) // 8 * h - r.choice((0, 0, 1, 40)))))
		e = b"/Subtype/Image/Width %s/Height %s/BitsPerComponent %s" % tuple(b"%d" % v if r.random() < .93 else odd(r) for v in (w, h, bpc))
		e += r.choice((b"/ImageMask true", b"/ColorSpace " + r.choice(cs), b"/ColorSpace " + r.choice(cs), b"/ColorSpace " + r.choice(cs) + b"/Decode[1 0 1 0 1 0]", b""))
		if xs and r.random() < .4:
			e += r.choice((b"/SMask ", b"/Mask ")) + xs[0]
		xs.append(b"%d 0 R" % p.stream(d, e))
	n = p.add(b"")
	xs.append(b"%d 0 R" % n)
	names = {k: [a for a, _ in v] for k, v in res.items()}
	names["XObject"] = [b"/X%d" % i for i in range(len(xs))]
	form = p.stream(content(r, names, 1), b"/Subtype/Form/BBox[%s]/Matrix[1 0 0 1 %s %s]%s/Resources %d 0 R" % (b" ".join(operand(r) for _ in range(4)), operand(r), operand(r),
		r.choice((b"", b"/Group<</S/Transparency>>")), n + 2))
	p.objs[n] = p.objs[form]
	res["XObject"] = [(b"/X%d" % i, x) for i, x in enumerate(xs)]
	res["ExtGState"] = [(b"/G0", b"<</ca %s/CA %s/LW %s/BM/Multiply>>" % (operand(r), operand(r), operand(r))),
		(b"/G1", b"<</SMask<</S/%s/G %d 0 R/BC[0]>>>>" % (r.choice((b"Luminosity", b"Alpha")), n)), (b"/G2", b"<</SMask/None/D[[3 0] 1]>>")]
	names["ExtGState"] = [b"/G0", b"/G1", b"/G2"]
	while len(p.objs) < n + 2:
		p.add(b"null")
	rd = b"<<" + b"".join(b"/%s<<%s>>" % (k.encode(), b"".join(a + b" " + v for a, v in l)) for k, l in res.items()) + b">>"
	if len(p.objs) == n + 2:
		p.add(rd)
	else:
		p.objs[n + 2] = rd if b"stream\n" not in p.objs[n + 2] else p.objs[n + 2]
	pages = p.add(b"")
	kids = []
	for _ in range(r.randint(1, 2)):
		cs1 = b"%d 0 R" % p.stream(content(r, names))
		ann = b"/Annots[<</Subtype/Link/Rect[%s]/A<</S/URI/URI(http://a.b/)>>>> <</Subtype/Link/Rect[0 0 9 9]/Dest[%d 0 R/Fit]>> <</Subtype/Link/Rect[0 0 9 9]/Dest(x)>>]" % (
			b" ".join(operand(r) for _ in range(4)), pages + 1)
		kids.append(p.ref(b"<</Type/Page/Parent %d 0 R/MediaBox[%s]/Resources %d 0 R/Contents %s%s%s>>" % (pages, r.choice((b"0 0 612 792", b"0 0 612 792", b"0 0 20 20",
			b" ".join(operand(r) for _ in range(4)))), n + 2, r.choice((cs1, b"[" + cs1 + b" " + cs1 + b"]")), r.choice((b"", ann)), r.choice((b"", b"/Rotate 90", b"/Rotate " + operand(r))))))
	if r.random() < .1:
		kids.append(b"%d 0 R" % pages)
	p.objs[pages] = b"<</Type/Pages/Count %s/Kids[%s]>>" % (r.choice((b"%d" % len(kids), operand(r))), b" ".join(kids))
	names2 = b"/Names<</Dests<</Names[(x)[%d 0 R/Fit]]>>>>" % (pages + 1)
	return p, p.add(b"<</Type/Catalog/Pages %d 0 R%s>>" % (pages, names2))


@kind
def pdf(r):
	"""every feature the reader has, its numbers now and then not what they should be, the file about them whole"""
	p, root = anypdf(r)
	for _ in range(r.choice((0, 0, 1, 3))):
		i = r.randrange(1, len(p.objs))
		b = p.objs[i]
		ns = list(re.finditer(rb"(?<=[ \[/])\d+(?=[ \]/>])", b[:400]))
		if ns:
			m = r.choice(ns)
			p.objs[i] = b[:m.start()] + odd(r) + b[m.end():]
	b = p.write(root)
	if r.random() < .15:
		b = mutate(r, b)
	return Case(PROBE + "pdf f.pdf", {"f.pdf": b}, ok=True, check=answers)
