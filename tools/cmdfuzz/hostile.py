#
# hostile.py -- damaged and senseless input for the programs that read what
# others wrote. The output is not looked at: a program says what is wrong with
# a status, it does not die of an exception, hang, or eat the heap.
#

import json

import rx
from common import PUNCT, Case, data, kind, line, mutate, q, text, word


def junk(r, seeds, n=None):
	b = r.choice(seeds)
	b = b.encode() if isinstance(b, str) else b
	if r.random() < .3:
		c = r.choice(seeds)
		c = c.encode() if isinstance(c, str) else c
		i, j = r.randint(0, len(b)), r.randint(0, len(c))
		b = b[:i] + c[j:]
	return mutate(r, b, n)


def arg(b):
	"""bytes as an argument: what sh can hold in quotes"""
	return q(b.decode("utf-8", "replace").replace("\0", "").replace("\r", ""))


@kind
def scripts(r):
	"""garbage as the program of a filter that has one"""
	s = {
		"sed": ["s/a/b/g", "/a/,/b/d", "1,3{p;x}", "y/ab/cd/", ":a\nb a", "$!N;P;D", "s/(a)(b)/\\2\\1/p", "a\\\nx", "s/a/\\9/", "/x/{{{p}}}", "t x;:x"],
		"grep": ["(a|b)*c", "[^a-z]+$", "^(ab?)+", "\\(x", "a**", "()", "[]", "[a-", "(((", "x|", "[z-a]"],
		"awk": ['{print $1}', 'BEGIN{x="a";print length(x)}', '/a/{gsub(/b/,"c");print}', 'function f(a){return f(a)}', '{a[$1]++}END{for(i in a)print i}'],
		"tr": ["a-z", "\\x41", "\\777", "z-a", "a-", "\\", "\\x", "--"],
	}
	p = r.choice(list(s))
	a = arg(junk(r, s[p]))
	if ":a" in a or "b" in a and p == "sed" and ("b a" in a or "t " in a or ":x" in a or "D" in a):
		return None		# a loop is what such a script asks for
	if p == "awk" and ("while" in a or "for(;" in a or "f(a)" in a):
		return None
	if a[:1] == "-" or a[:2] == "'-":
		return None
	if p == "sed" and ("w" in a or "r" in a):
		return None
	return Case("%s %s%s" % (p, a, " x" if p == "tr" else ""), {"in": text(r)})


@kind
def tools(r):
	"""damaged input for the readers"""
	t = {
		"m4": ["define(`f',`$1$2')f(a,b)\n", "ifelse(a,b,c,d)eval(1+2*3)", "substr(abcdef,2,3)index(ab,b)len(xyz)", "translit(abc,a-c,x)changequote([,])",
			"eval(1/0)eval(2**70)", "incr(4)divert(1)x\nundivert", "dnl x\n"],
		"calc": ["print 1+2", "a=[1,2,3];print a[1]", "print sin(1)^2", "x=1/0", "print 0x10|3", "fn f(x){return x*2;}print f(2)", "for(i=0;i<3;i++)print i"],
		"tsort": ["a b\nb c\nc a\n", "a a\nb a\n", "a\n"],
		"freq": ["abc"], "xd": ["abc\0def"], "xd -c": ["abc\0def\x80"], "xd -2x": ["abcd"], "tcs -f latin1 -t utf8": [b"\xe9\xff abc"],
		"tcs -f utf8 -t utf16": ["é日🚀"], "tcs -f utf16 -t utf8": [b"\xfe\xff\0a\xd8\x3d\xde\x80", b"\xff\xfea\0"], "tcs -f shift_jis": [b"\x82\xa0\x83\x41"],
		"tcs -f big5": [b"\xa4\x40\xa4\x41"], "tcs -f gb2312": [b"\xb0\xa1\xb0\xa2"], "tcs -f euc-jp": [b"\xa4\xa2\x8e\xb1"],
		"man2txt in": [".TH X 1\n.SH NAME\nx \\- y\n.PP\n.B a\n.EX\n x\n.EE\n.IP \\(bu 3\nz\\fBq\\fP\n", ".TP\n.BR a (1)\n"],
		"md/fmt": ["# a\n\n- b\n  c\n\n```\nx\n```\n| a | b |\n|---|---|\n> q\n"],
		"unicode": ["x"], "uniq -d": ["a\na\n"], "cut -c 2-": ["abc"], "wc -lwceb": [b"a\x80 \xe2\x82"], "strings": [b"\x80abcdefgh"],
		"fmt": ["a b c\n\td\n"], "sort -n": ["1\nx\n-\n"], "look a in": ["a\nb\n"], "look -n 3 in": ["1\n3\n"], "look -df a in": ["A b\nb-c\n"],
		"units": ["1 inch\ncm\n"], "p": ["a\n"], "tokenize": ["a 'b c' d\n"], "ar t in": [b"!<arch>\nfoo/            0           0     0     644     4         `\nabcd"],
		"date `{cat}": ["1000000000", "0"], "sum in": ["abc"], "yacc in": ["%{\n%}\n%token A\n%%\ns: A s | ;\n%%\n"],
		"disdump in": [], "calc -s": ["1+1"], "tail -r in": ["a\nb"],
	}
	k = r.choice(sorted(t))
	seeds = t[k] or [data(r)]
	return Case(k, {"in": junk(r, seeds)})


@kind
def ndb(r):
	"""attribute databases, ndb(6)"""
	s = ["sys=a ip=1.2.3.4 dom=a.b\n\tauth=x\n\nsys=b ip=5.6.7.8\n", "ipnet=x ip=10.0.0.0 ipmask=255.0.0.0\n\tdns=1.1.1.1\n", "database=\n\tfile=in\n", "sys='a b' x=\"q\"\n#c\n"]
	b = junk(r, s)
	if b"file" in b and r.random() < .8:
		return None
	return Case("ndb/query -f in %s %s" % (r.choice(["sys", "ip", "x", "dom"]), r.choice(["a", "b", "1.2.3.4"])), {"in": b})


@kind
def shsyntax(r):
	"""what is no program is refused by sh, whatever it is"""
	s = ["if {~ a b} {echo x} {echo y}\n", "for i in a b c {echo $i}\n", "x=`{echo a}; echo $x^b $\"x $#x\n", "fn f {echo $*}; f a\n", "a | b |[2] c >[2=1] < d >> e &\n",
		"echo 'a''b' \"{echo c}\n", "x=(a b (c d))^e; {echo}{echo}\n", "(a b)=(1 2 3); echo ${hd $a}\n", "@{echo x}; ! {echo y}\n", "<{echo a} >{cat}\n"]
	b = junk(r, s).replace(b"\0", b"")
	# run nothing: the text is read as a block's body and only made text again
	return Case("load std; x=${parse \"{cat}}; echo $x > t", {"in": b"{" + b + b"}"})


def jsonval(r, d=3):
	k = r.randrange(7 if d else 5)
	if k == 0:
		return r.choice([0, -1, 1.5, 1e300, 2 ** 53, -2 ** 63, 1e-300])
	if k in (1, 2):
		return line(r, 2)
	if k == 3:
		return r.choice([True, False, None])
	if k == 4:
		return r.choice(["\u0000", "\ud83d\ude80", "\\", '"', "\x7f"])
	if k == 5:
		return [jsonval(r, d - 1) for _ in range(r.randint(0, 3))]
	return {word(r, 3): jsonval(r, d - 1) for _ in range(r.randint(0, 3))}


# what tcs calls a charset, and Python
CHARSETS = {"iso-8859-1": "latin-1", "iso-8859-2": "iso8859-2", "iso-8859-3": "iso8859-3", "iso-8859-4": "iso8859-4", "iso-8859-5": "iso8859-5",
	"iso-8859-6": "iso8859-6", "iso-8859-7": "iso8859-7", "iso-8859-8": "iso8859-8", "iso-8859-9": "iso8859-9", "iso-8859-10": "iso8859-10",
	"iso-8859-15": "iso8859-15", "big5": "big5", "utf-8": "utf-8", "utf-16": "utf-16", "utf-16le": "utf-16-le", "utf-16be": "utf-16-be",
	"ibm437": "cp437", "ibm850": "cp850", "ibm866": "cp866", "windows-1250": "cp1250", "windows-1251": "cp1251", "windows-1252": "cp1252",
	"windows-874": "cp874", "koi8-r": "koi8-r", "gb2312": "gb2312", "euc-jp": "euc_jp", "windows-31j": "cp932"}

# lib/convcs's tables are of another edition than Python's, or leave out
# characters (ibm866 its box drawing)
OTHERS = ("big5", "gb2312", "iso-8859-7", "iso-8859-8", "iso-8859-10", "ibm437", "ibm850", "ibm866", "windows-31j")


@kind
def charsets(r):
	"""tcs(1), convcs(2): text of a charset read as Python reads it, and any
	bytes at all without dying"""
	cs = r.choice(list(CHARSETS))
	py = CHARSETS[cs]
	if r.random() < .5:
		n = r.choice([1, 2, 3, 10, 100, 9000])
		if r.random() < .5:
			b = r.randbytes(n)
		else:
			b = bytes(r.choice([0, 0x40, 0x7f, 0x80, 0x8e, 0x8f, 0xa0, 0xa1, 0xf7, 0xf8, 0xfe, 0xff]) for _ in range(n))
		return Case("tcs -f %s" % cs, {"in": b}, ok=True)
	t = ""
	for _ in range(r.choice([1, 5, 40, 5000])):
		if r.random() < .3:
			t += r.choice("abc \n<&")
			continue
		if py.startswith("utf"):
			t += r.choice("é日ß🚀")
			continue
		k = bytes([r.randrange(0xa1, 0xf0 if py == "cp932" else 0xff)] + [r.randrange(0xa1, 0xff)] * (py in ("big5", "gb2312", "euc_jp", "cp932")))
		x = k.decode(py, "ignore")
		if len(x) == len(k.decode(py, "replace")) and x.encode(py, "ignore") == k:
			t += x
	if cs in OTHERS:
		# the tables differ in places: a character for each, at least
		return Case("tcs -f %s" % cs, {"in": t.encode(py)}, ok=True,
			check=lambda x: None if len(x.out.decode()) == len(t) else "%d characters, want %d" % (len(x.out.decode()), len(t)))
	return Case("tcs -f %s" % cs, {"in": t.encode(py)}, want=t.encode(), ok=True)
