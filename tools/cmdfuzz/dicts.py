#
# dicts.py -- dict(7): dictionaries made here, bound over /lib/dict, looked
# words up in, and given commands and entries that are none.
#

import re

from common import Case, kind, line, mutate, q, word

NS = "load std; pctl forkns; bind . /lib/dict; "


def fold(s):
	t = "aaaaaaaceeeeiiiidnooooo\0ouuuuy\0\0" * 2
	o = ""
	for c in s:
		if "\xc0" <= c <= "\xff" and t[ord(c) - 0xc0] != "\0" and c != "\xff":
			c = t[ord(c) - 0xc0]
		o += "y" if c == "\xff" else chr(ord(c) + 32) if "A" <= c <= "Z" else c
	return o


def index(ents):
	"""(headword, offset)s as the index file, sorted as dict wants it"""
	return "".join("%s\t%d\n" % e for e in sorted(ents, key=lambda e: (fold(e[0]).encode(), e[0].encode(), e[1]))).encode()


def head(r):
	return "".join(r.choice("abcdeABÉéß日🚀 -'" if r.random() < .3 else "abcde") for _ in range(r.randint(1, 6))).strip() or "a"


def simpledict(r):
	b, ents = b"", []
	for i in range(r.choice([1, 2, 3, 20, 200])):
		h = head(r)
		ents.append((h, len(b), "%s\tn%d." % (h, i)))
		b += (ents[-1][2] + "\n").encode()
	return b, ents


@kind
def dict_(r):
	"""a word is found with every entry it has, whatever its place in the index"""
	b, ents = simpledict(r)
	w = r.choice(ents)[0] if r.random() < .85 else head(r)
	if r.random() < .3:	# a regular expression that both read alike
		w = "".join(r.choice([c, c, c, c + "*", c + "?", c + "+", ".", "[a-c]", "(%s|x)" % c]) for c in w if c.isalpha() and c.isascii())
		w = r.choice([w, w, w + "|" + r.choice("abc") + ".*"])
	if w[:1] in ("", "-", "|"):
		return None
	want = [t.split("\t")[1] for h, _, t in ents if re.fullmatch(fold(w), fold(h))]

	def check(x):
		got = re.findall(r"n\d+\.", x.out.decode())
		if got != want:
			return "found %s, want %s" % (got[:8], want[:8])
	return Case(NS + "dict -d simple %s" % q(w), {"simple": b, "simpleindex": index([e[:2] for e in ents])}, check=check)


ENTRIES = {
	"simple": ("simpleindex", ["a\tb c\n", "abc\t\n"]),
	"roget": ("rogetindex", ["#1. Existence. -- N. existence, being; [ x ] entity &c (absolute) 1; a &c 2.\n   V. exist, be; -- [Phr] {x} a\n", "12 a -- b\n"]),
	"oeis": ("oeisidx", ["%I A000001\n%S A000001 0,1,1\n%N A000001 Number of groups.\n"]),
	"pga": ("pgaindex", ["EText-No.</font> 1<br><font>Title:</font> A ''b''<br><font>Author:</font> C, D<br/>[[x]] ==y==\n"]),
	"wp": ("wpindex", ["<page>\n<title>A b</title>\n<text xml:space=\"preserve\">'''A''' [[b|c]] {{d}} &lt;ref&gt;e&lt;/ref&gt; == f ==\n* g</text>\n</page>\n"]),
	"oed": ("oed2index", ["<e><hg><hl><cf>A</cf>, a.</hl> <pr>(e&imac.)</pr></hg> <s4 n=1><s6 n=a>x &es.y <gk>alpha</gk> <qp><q><qd>1300</qd> <a>B</a></q></qp></s6></s4></e>", "<ve>&hom.b"]),
	"pgw": ("pgwindex", ["<p><hw>A*bate\"</hw> (#), <pos>v. t.</pos> <ety>[OF. <ets>abatre</ets>]</ety> <sn>1.</sn> <def>To b&ecr;at &ldquo;x&rdquo; <i>y</i>.</def></p>\n", "<h1>A</h1>\n"]),
}
FILES = {"wp": "wikipedia", "oed": "oed2"}
CMDS = ["/a/", "/a/P", "!a!h", "#0p", "#0", "#1r", "#99999999999p", ".", ".+", "+", "-", ".-p", "1p", "2", "p", "h", "a", "r", "P", "H", "A", "R", "", "/", "!", "#", "x", "/a.*/A", "/[a/",
	"/(((/", "/*/", "/\\/", "9999999999p", "/a/+-", "//"]


@kind
def dictbad(r):
	"""entries, indexes and commands that are none: said, no crash or loop"""
	d = r.choice(list(ENTRIES))
	i, es = ENTRIES[d]
	b = "".join(r.choice(es) for _ in range(r.randint(1, 5))).encode()
	if r.random() < .7:
		b = mutate(r, b)
	x = index([(word(r, 4), r.choice([0, 0, len(b) // 2, len(b), 5])) for _ in range(r.randint(0, 6))] + [("a", 0)])
	if r.random() < .3:
		x = mutate(r, x)
	cmds = [r.choice(CMDS) if r.random() < .9 else line(r) for _ in range(r.randint(1, 8))]
	return Case(NS + "dict -d %s" % d, {FILES.get(d, d): b, i: x, "in": "\n".join(cmds + r.choice([[], [""]])).encode()})
