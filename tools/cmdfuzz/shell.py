#
# shell.py -- sh(1), its loadable modules, test and expr.
#

import re

import rx
from common import Case, Skip, kind, line, q, word


def ansi(v):
	v &= (1 << 64) - 1
	return v - (1 << 64) if v >> 63 else v


@kind
def expr(r):
	"""${expr}: 64-bit integers in reverse Polish, sh-expr(1)"""
	return polish(r, "expr", ansi)


@kind
def mpexpr(r):
	"""${expr} from mpexpr: integers of any size, sh-expr(1)"""
	return polish(r, "mpexpr", lambda v: v)


def polish(r, mod, ansi):
	st, l = [], []

	def num():
		v = r.choice([0, 1, 2, 3, 10, -1, -7, 2147483647, -2147483648, 1 << 40, r.randint(-99, 99)] + [(1 << 90) + 7, -(1 << 90)] * (mod == "mpexpr"))
		if r.random() < .15:
			b = r.choice([2, 8, 16, 36])
			d, x = "", abs(v)
			while x or not d:
				d = "0123456789abcdefghijklmnopqrstuvwxyz"[x % b] + d
				x //= b
			return v, ("-" if v < 0 else "") + "%dr%s" % (b, d)
		return v, str(v)
	bad = False
	for _ in range(r.randint(1, 9)):
		if len(st) < 2 or r.random() < .4:
			v, s = num()
			st.append(v)
			l.append(s)
			continue
		op = r.choice(["+", "-", "x", "*", "/", "%", "and", "or", "xor", "~", "_", "<<", "shl", ">>", "=", "==", "eq", "!=", "neq",
			">", "gt", "<", "lt", "<=", "le", ">=", "ge", "!", "not"])
		l.append(op)
		b = st.pop()
		if op in ("~", "_", "!", "not"):
			st.append({"~": ~b, "_": ansi(-b)}.get(op, int(b == 0)))
			continue
		a = st.pop()
		if op in "/%" and b == 0:
			bad = True
			break
		if op in ("<<", "shl", ">>") and not 0 <= b < 64:
			return None
		if op in "/%":
			d = abs(a) // abs(b) * (1 if (a < 0) == (b < 0) else -1)
			st.append(ansi(d if op == "/" else a - d * b))
			continue
		st.append(ansi({"+": lambda: a + b, "-": lambda: a - b, "x": lambda: a * b, "*": lambda: a * b, "and": lambda: a & b,
			"or": lambda: a | b, "xor": lambda: a ^ b, "<<": lambda: a << b, "shl": lambda: a << b, ">>": lambda: a >> b,
			"=": lambda: a == b, "==": lambda: a == b, "eq": lambda: a == b, "!=": lambda: a != b, "neq": lambda: a != b,
			">": lambda: a > b, "gt": lambda: a > b, "<": lambda: a < b, "lt": lambda: a < b, "<=": lambda: a <= b,
			"le": lambda: a <= b, ">=": lambda: a >= b, "ge": lambda: a >= b}[op]()))
	return Case("load %s; echo ${expr %s}" % (mod, " ".join(q(x) for x in l)),
		want=None if bad else (" ".join(str(int(v)) for v in st) + "\n").encode(), ok=not bad)


@kind
def test(r):
	"""test(1)'s expressions over strings, integers and files that are there or not"""
	def e(d):
		k = r.random()
		if d and k < .2:
			a, b = e(d - 1), e(d - 1)
			return ["("] + a[0] + ["-a"] + b[0] + [")"], a[1] and b[1]
		if d and k < .4:
			a, b = e(d - 1), e(d - 1)
			return ["("] + a[0] + ["-o"] + b[0] + [")"], a[1] or b[1]
		if d and k < .5:
			a = e(d - 1)
			return ["!"] + a[0], not a[1]
		k = r.randrange(5)
		if k == 0:
			a, b = r.choice(["a", "b", "", "é"]), r.choice(["a", "b", "", "é"])
			return ([a, "=", b], a == b) if r.random() < .5 else ([a, "!=", b], a != b)
		if k == 1:
			a, b = r.choice([0, 1, 7, -1, -20, 100]), r.choice([0, 1, 7, -1, -20, 100])
			o, v = r.choice([("-eq", a == b), ("-ne", a != b), ("-gt", a > b), ("-lt", a < b), ("-ge", a >= b), ("-le", a <= b)])
			return [str(a), o, str(b)], v
		if k == 2:
			a = r.choice(["", "x"])
			return (["-n", a], a != "") if r.random() < .5 else (["-z", a], a == "")
		f = r.choice(["file", "empty", "dir", "none"])
		o, v = r.choice([("-f", f in ("file", "empty")), ("-d", f == "dir"), ("-e", f != "none"), ("-s", f == "file"), ("-r", f != "none")])
		if f == "dir" and o == "-s":
			return ["-n", "x"], True
		return [o, f], v
	l, v = e(3)
	return Case("test " + " ".join(q(x) for x in l), {"file": b"x", "empty": b"", "dir/": None}, ok=v)


class Sh:
	"""A small sh(1): random programs whose output the model knows."""

	def __init__(self, r):
		self.r = r
		self.v = {}		# variables: lists
		self.out = []
		self.n = 0

	def words(self, k=3):
		"""(written, list)"""
		r = self.r
		s, l = [], []
		for _ in range(r.randint(1, k)):
			a, b = self.word()
			s.append(a)
			l += b
		return " ".join(s), l

	def word(self):
		r = self.r
		k = r.random()
		names = list(self.v)
		if names and k < .25:
			n = r.choice(names)
			return "$" + n, self.v[n]
		if names and k < .33:
			n = r.choice(names)
			return "$#" + n, [str(len(self.v[n]))]
		if names and k < .4:
			n = r.choice(names)
			return '$"' + n, [" ".join(self.v[n])]
		if names and k < .5:
			n = r.choice(names)
			w = r.choice(["a", "é", "x.b"])
			if self.v[n]:
				return "$" + n + "^" + w, [x + w for x in self.v[n]]
		if k < .56:
			a = [word(r, 3, .1, 0) for _ in range(2)]
			w = r.choice(["p", "q"])
			return "(" + " ".join(a) + ")^" + w, [x + w for x in a]
		w = word(r, 5, .08, .25)
		if r.random() < .1:
			w = r.choice(["", "a b", "it's", "''", "a\nb", "$x", "{}", "=", "`"])
		return q(w), [w]

	def glob(self, s):
		"""a pattern of sh(1), and whether s matches it"""
		r = self.r
		p, i, ok = "", 0, True
		while i < len(s):
			c = s[i]
			k = r.random()
			if k < .15:
				p += "?"
			elif k < .3:
				p += "*"
				i += r.randint(0, len(s) - i)
				continue
			elif k < .35 and c.isalnum() and c.isascii():
				p += "[" + r.choice(["a-z0-9", c, "x" + c]) + "]"
				ok = ok and (True)
				if p.endswith("[a-z0-9]"):
					ok = ok and (c.isdigit() or c.islower())
			elif k < .4:
				p += "Q"
				ok = False
			elif not (c.isalnum() and c.isascii()):
				p += "?"
			else:
				p += c
			i += 1
		if not ok and "*" in p:
			raise Skip()
		if r.random() < .1:
			return p + "*", ok
		return p, ok

	def cond(self):
		r = self.r
		k = r.randrange(3)
		if k == 0:
			b = r.random() < .5
			return ("{~ a a}" if b else "{~ a b}"), b
		if k == 1:
			s = word(r, 5, 0, 0)
			p, ok = self.glob(s)
			# as it stands where no file here can match it, or sh
			# puts their names in its place
			if p[0] in "*?[" or p[0] in "inoteu" or r.random() < .3:
				p = q(p)
			return "{~ %s %s}" % (q(s), p), ok
		a, b = self.word(), self.word()
		if len(a[1]) != 1 or len(b[1]) != 1 or any(c in b[1][0] for c in "*?[\\") or b[0][0] not in "'" and not b[1][0].isalnum():
			return "{! {~ x y}}", True
		return "{~ %s %s}" % (a[0], b[0]), a[1] == b[1]

	def stmt(self, d):
		r = self.r
		self.n += 1
		if self.n > 60:
			raise Skip()
		k = r.random()
		if d == 0 or k < .4:
			s, l = self.words()
			if l and l[0] == "-n":
				raise Skip()
			self.out.append(" ".join(l) + "\n")
			return r.choice(["echo %s", "{echo %s}", "echo %s | cat", "echo %s | cat | cat"]) % s
		if k < .65:
			n = r.choice(["u", "v", "w"])
			s, l = self.words()
			self.v[n] = l
			return "%s=%s" % (n, s if s.startswith("(") and s.endswith(")") and s.count("(") == 1 else "(" + s + ")")
		if k < .8:
			c, v = self.cond()
			save, o = dict(self.v), len(self.out)
			a = self.block(d - 1)
			if not v:
				self.v, self.out = save, self.out[:o]
			save, o = dict(self.v), len(self.out)
			b = self.block(d - 1)
			if v:
				self.v, self.out = save, self.out[:o]
			return "if %s %s %s" % (c, a, b)
		if k < .92:
			s, l = self.words()
			w, x = self.words(2)
			if "$i" in w:
				raise Skip()
			for i in l:
				self.out.append(" ".join([i] + x) + "\n" if True else "")
			if any(i == "-n" for i in l):
				raise Skip()
			return "for i in %s {echo $i %s}" % (s, w)
		s, l = self.words()
		t = " ".join(l) + "\n"
		n = r.choice(["u", "v"])
		self.v[n] = t.split()
		return "%s=`{echo %s}" % (n, s)

	def block(self, d):
		return "{" + self.r.choice([";", "\n"]).join(self.stmt(d) for _ in range(self.r.randint(1, 3))) + "}"


@kind
def sh(r):
	"""programs run as written, and again after sh has made text of them and
	read it back: the two print the same"""
	s = Sh(r)
	try:
		p = "\n".join(s.stmt(2) for _ in range(r.randint(1, 6)))
	except Skip:
		return None
	w = "".join(s.out).encode()
	if r.random() < .5:
		return Case("load std\nu=();v=();w=()\n" + p, want=w)
	return Case("load std\nu=();v=();w=()\nb={%s}\necho $b > text\n$b > o1\nc=\"{cat text}\n$c > o2\ncat o2\ncmp o1 o2" % p, want=w, ok=True)


def showlist(l):
	return "".join("<%s>" % w for w in l) + ".\n"


@kind
def shlist(r):
	"""sh-std(1)'s ${hd}, ${tl}, ${index}, ${split} and ${join}, its loops with
	break and continue, and getlines"""
	SHOW = "{for i in $x {echo -n '<'^$i^'>'}; echo .}"
	l = [r.choice([word(r, 5, .1, .2), word(r, 5, .1, .2), "", "a b", "a\nb", "é"]) for _ in range(r.randint(0, 5))]
	ql = " ".join(q(w) for w in l)
	k = r.randrange(9)
	if k == 0:
		return Case("load std; x=${hd %s}; %s; x=${tl %s}; %s" % (ql, SHOW, ql, SHOW), want=(showlist(l[:1]) + showlist(l[1:])).encode(), ok=True)
	if k == 1:
		n = r.randint(-2, 7)
		return Case("load std; x=${index %d %s}; %s" % (n, ql or "''", SHOW), want=showlist((l or [""])[n-1:n] if n > 0 else []).encode(), ok=True)
	if k == 2:
		seps = r.choice([":", " ", ":,", "é", "ab", "a-c", ""])
		s = "".join(r.choice(["a", "b", ":", ",", " ", "é", "-", "x"]) for _ in range(r.randint(0, 9)))
		w, cur = [], ""
		for c in s:
			if c in seps:
				if cur:
					w.append(cur)
				cur = ""
			else:
				cur += c
		if cur:
			w.append(cur)
		if r.random() < .3:
			return Case("load std; ifs=%s; x=${split %s}; ifs=' '; %s" % (q(seps), q(s), SHOW), want=showlist(w).encode(), ok=True)
		return Case("load std; x=${split %s %s}; %s" % (q(seps), q(s), SHOW), want=showlist(w).encode(), ok=True)
	if k == 3:
		sep = r.choice(["", ",", " ", "é", ", "])
		return Case("load std; x=${join %s %s}; %s" % (q(sep), ql, SHOW), want=showlist([sep.join(l)]).encode(), ok=True)
	if k in (4, 5):
		loop = r.choice(["for i in %s", "apply"])
		v = "$i" if loop[0] == "f" else "$1"
		stop = r.choice(l) if l else "z"
		how = r.choice(["break", "continue"])
		o = []
		for w in l:
			if w == stop:
				if how == "break":
					break
				continue
			o.append(w + "\n")
		body = "{if {~ %s %s} {raise %s}; echo %s}" % (v, "''" if stop == "" else "'" + re.sub(r"([][*?\\\\])", r"\\\1", stop).replace("'", "''") + "'", how, v)
		return Case("load std; " + ("for i in %s %s" % (ql, body) if loop[0] == "f" else "apply %s %s" % (body, ql)), want="".join(o).encode())
	seps = r.choice(["\n", "\n", ":", ":,", "\n:"])
	s = "".join(r.choice(["a", "b", ":", ",", " ", "é", "\n", "\n"]) for _ in range(r.randint(0, 12)))
	w, cur = [], ""
	for c in s:
		if c in seps:
			w.append(cur)
			cur = ""
		else:
			cur += c
	if cur:
		w.append(cur)
	how = r.choice([None, "break", "continue"])
	o = []
	for x in w:
		if x == "a" and how == "break":
			break
		if x == "a" and how == "continue":
			continue
		o.append("<%s>\n" % x)
	return Case("load std; getlines %s {%secho '<'^$line^'>'}" % ("" if seps == "\n" and r.random() < .5 else q(seps), "if {~ $line a} {raise %s}; " % how if how else ""),
		{"in": s.encode()}, want="".join(o).encode())


@kind
def shre(r):
	"""sh-regex(1): ${re} in each of its forms, and match"""
	alpha = "abc" + r.choice(["é", "x", "*", "-", " "])
	pat, t = rx.text(rx.gen(r, alpha, 3))
	SHOW = "{for i in $x {echo -n '<'^$i^'>'}; echo .}"

	def groups(x):
		return (x[0] == "grp") + sum(groups(y) for y in x[1:] if isinstance(y, tuple)) + sum(groups(y) for l in x[1:] if isinstance(l, list) and x[0] != "set" for y in l)

	def subject():
		return "".join(r.choice(alpha) for _ in range(r.randint(0, 7)))

	def group(m, s, n):
		try:
			g = m[2](n) if n <= groups(t) else None
		except (rx.Ambiguous, rx.TooMany):
			raise Skip()
		return s[g[0]:g[1]] if g else ""
	op = r.choice(["m", "M", "mg", "s", "sg", "g", "v", "match"])
	ws = [subject() for _ in range(1 if op[0] in "mM" and op != "match" else r.randint(1, 3))]
	args = " ".join(q(w) for w in ws)
	hit = [rx.match(t, w) for w in ws]
	if op == "match":
		return Case("load std regex; if {match %s %s} {echo yes} {echo no}" % (q(pat), args), want=b"yes\n" if all(hit) else b"no\n", ok=True)
	if op in "gv":
		o = [w for w, m in zip(ws, hit) if bool(m) == (op == "g")]
	elif op == "m":
		o = [ws[0][hit[0][0]:hit[0][1]]] if hit[0] else []
	elif op == "M":
		o = [group(hit[0], ws[0], n) for n in range(groups(t) + 1)] if hit[0] else []
	elif op == "mg":
		o, at, m = [], 0, hit[0]
		while m:
			o.append(ws[0][m[0]:m[1]])
			if m[0] == m[1]:
				break
			at = m[1]
			m = rx.match(t, ws[0], at)
	else:
		by = r.choice(["", "-", "<\\0>", "\\0\\0", "\\\\", "z\\1", "\\n"])
		o = []
		for w, m in zip(ws, hit):
			at, s = 0, ""
			while m:
				s += w[at:m[0]]
				i = 0
				while i < len(by):
					if by[i] == "\\" and i + 1 < len(by):
						i += 1
						s += group(m, w, int(by[i])) if by[i].isdigit() else by[i]
					else:
						s += by[i]
					i += 1
				at = m[1]
				if op == "s" or m[0] == m[1] or at == len(w):
					break
				m = rx.match(t, w, at)
			o.append(s + w[at:])
		args = q(by) + " " + args
	return Case("load std regex; x=${re %s %s %s}; %s" % (op, q(pat), args, SHOW), want=showlist(o).encode(), ok=True)


@kind
def shfile2chan(r):
	"""sh-file2chan(1): a file whose commands answer, refuse and fail, used in
	any order: each request has its own answer, and the file goes on"""
	f = "/chan/cf%d" % r.randrange(1 << 30)
	s = ["load std file2chan string",
		"data=start",
		"wr={if {~ ${rget data} 'bad*'} {raise 'no '^${rget data}} {~ ${rget data} 'err*'} {rerror refused} {~ ${rget data} 'tag*'} {rread x} {data=${rget data}}}",
		"file2chan %s {if {~ $data 'fail*'} {raise $data} {~ $data 'none*'} {} {rreadone $data}} %s" % (f, r.choice(["$wr", '"{echo $wr}', "$wr {raise close}"]))]
	data, want = "start", []
	for _ in range(r.randint(2, 8)):
		if r.random() < .5:
			w = r.choice(["", "bad", "err", "tag", "fail", "none"]) + word(r, 5, .1, 0)
			s.append("{echo -n %s > %s} >[2] e; if {~ $status ''} {echo w} {echo refused}" % (q(w), f))
			bad = w[:3] in ("bad", "err", "tag")
			want.append("refused" if bad else "w")
			if not bad:
				data = w
		else:
			s.append("x=\"{cat %s >[2] e}; echo '<'^$\"x^'>'" % f)
			want.append("<%s>" % ("" if data[:4] in ("fail", "none") else data))
	s.append("kill $apid")
	return Case("\n".join(s), want="".join(w + "\n" for w in want).encode())


@kind
def quote(r):
	"""${quote} gives one line that reads back as the same list; echo gives
	its words as they are"""
	l = [r.choice([word(r, 8, .1, .5), line(r, punct=.4), "", "a\nb", " ", "it''s", "\\", "=x", "a\"b", "-n"]) for _ in range(r.randint(1, 5))]
	return Case("load std; x=(%s); echo ${quote x $x} > t; (nil y)=${unquote \"{cat t}}; for i in $y {echo '<'^$i^'>'}" % " ".join(q(w) for w in l),
		want="".join("<%s>\n" % w for w in l).encode(), ok=True)


@kind
def shstring(r):
	"""sh-string(1)"""
	s = line(r, 3)
	cl = r.choice([" \t", "a-z", "^a-z", ":", "0-9", "xyz"])

	def inn(c):
		neg = cl[0] == "^"
		b = cl[1:] if neg else cl
		if "-" in b:
			hit = b[0] <= c <= b[2]
		else:
			hit = c in b
		return hit != neg

	def split(l):
		i = 0
		while i < len(s) and not inn(s[i]):
			i += 1
		return [s[:i], s[i:]]
	k = r.randrange(9)
	a, b = r.randint(0, 12), r.randint(0, 12)
	low = "".join(c.lower() if c.isascii() else c for c in s)
	up = "".join(c.upper() if c.isascii() else c for c in s)
	i = 0
	while i < len(s) and inn(s[i]):
		i += 1
	j = len(s)
	while j > 0 and not inn(s[j - 1]):
		j -= 1
	f = [""]
	for c in s:
		if inn(c):
			f.append("")
		else:
			f[-1] += c
	e, w = [("splitl %s %s" % (q(s), q(cl)), split(s)), ("splitr %s %s" % (q(s), q(cl)), [s[:j], s[j:]]),
		("drop %s %s" % (q(s), q(cl)), [s[i:]]), ("take %s %s" % (q(s), q(cl)), [s[:i]]),
		("tolower " + q(s), [low]), ("toupper " + q(s), [up]), ("len " + q(s), [str(len(s))]),
		("slice %d %d %s" % (a, b, q(s)), [s[a:b] if a < b else ""]), ("fields %s %s" % (q(cl), q(s)), f)][k]
	return Case("load std string; for i in ${%s} {echo '<'^$i^'>'}" % e, want="".join("<%s>\n" % x for x in w).encode(), ok=True)


class Raised(Exception):
	pass


class Control:
	"""sh-std(1)'s control flow: a random program, and what it does by the page"""
	NAMES = ["a", "ab", "abc", "b", "x y", "", "break", "continue"]

	def __init__(self, r):
		self.r, self.n, self.loops, self.fns = r, 0, 0, []

	def block(self, d, loop=False):
		return [self.stmt(d, loop) for _ in range(self.r.randint(1, 3))]

	def stmt(self, d, loop):
		r = self.r
		self.n += 1
		if self.n > 50:
			raise Skip()
		if d == 0 or r.random() < .35:
			k = r.randrange(7)
			if k == 0:
				return ("status", r.choice(["", "bad", "a"]))
			if k == 1:
				return ("raise", r.choice(["break", "continue"]) if loop and r.random() < .6 else r.choice(self.NAMES))
			if k == 2:
				return ("reraise",)
			if k == 3 and self.fns:
				return ("call", r.choice(self.fns), [word(r, 3, 0, 0) for _ in range(r.randint(0, 2))])
			return ("show", word(r, 3, 0, 0))
		k = r.randrange(8)
		if k < 3:
			return ("rescue", r.choice(self.NAMES + ["*", "a*", "ab*", "x*", "bre*"]), self.block(d - 1, loop), self.block(d - 1, loop))
		if k == 3:
			return (r.choice(["and", "or"]), [self.block(d - 1, loop) for _ in range(r.randint(0, 3))])
		if k == 4:
			return ("if", [self.block(d - 1, loop) for _ in range(r.randint(2, 5))])
		if k == 5:
			return ("not", self.block(d - 1, loop))
		self.loops += 1
		if k == 6:
			return ("while", self.loops, r.randint(0, 3), self.block(d - 1, True))
		return (r.choice(["for", "apply"]), "i%d" % self.loops, [word(r, 3, 0, 0) for _ in range(r.randint(0, 3))], self.block(d - 1, True))

	def text(self, b):
		return "{" + "; ".join(self.write(s) + "; st" for s in b[:-1]) + ("; " if b[1:] else "") + self.write(b[-1]) + "}"

	def write(self, s):
		k = s[0]
		if k == "status":
			return "status " + q(s[1])
		if k == "raise":
			return "raise " + q(s[1])
		if k == "reraise":
			return "raise"
		if k == "call":
			return " ".join([s[1]] + s[2])
		if k == "show":
			return "echo %s $* '('^$\"exception^')'" % s[1]
		if k == "rescue":
			return "rescue %s %s %s" % (q(s[1]), self.text(s[2]), self.text(s[3]))
		if k in ("and", "or", "if"):
			return " ".join([k] + [self.text(b) for b in s[1]])
		if k == "not":
			return "! " + self.text(s[1])
		if k == "while":
			return "n%d=(); while {! {~ $#n%d %d}} {n%d=($n%d x); %s" % (s[1], s[1], s[2], s[1], s[1], self.text(s[3])[1:])
		if k == "for":
			return " ".join(["for", s[1], "in"] + s[2] + ["{echo $%s; %s" % (s[1], self.text(s[3])[1:])])
		return " ".join(["apply", self.text(s[3])] + s[2])

	def run(self, b, args, exc):
		for i, s in enumerate(b):
			st = self.do(s, args, exc)
			if i < len(b) - 1:
				self.out.append("<%s>" % st)
		return st

	def do(self, s, args, exc):
		k = s[0]
		if k == "status":
			return s[1]
		if k == "raise":
			raise Raised(s[1])
		if k == "reraise":
			raise Raised("bad raise context" if exc is None else exc)
		if k == "call":
			return self.run(self.bodies[s[1]], s[2], exc)
		if k == "show":
			self.out.append(" ".join([s[1]] + args + ["(%s)" % (exc or "")]))
			return ""
		if k == "rescue":
			try:
				return self.run(s[3], args, exc)
			except Raised as e:
				n, p = e.args[0], s[1]
				if not (n.startswith(p[:-1]) if p.endswith("*") else n == p):
					raise
			return self.run(s[2], args, n)
		if k in ("and", "or"):
			st = ""
			for b in s[1]:
				st = self.run(b, args, exc)
				if (st == "") == (k == "or"):
					break
			return st
		if k == "if":
			l, st = s[1], ""
			while len(l) > 1:
				st = self.run(l[0], args, exc)
				if st == "":
					return self.run(l[1], args, exc)
				l = l[2:]
			return self.run(l[0], args, exc) if l else st
		if k == "not":
			return "" if self.run(s[1], [], exc) else "false"
		st = ""
		for w in ([None] * s[2] if k == "while" else s[2]):
			if k == "for":
				self.out.append(w)
			try:
				st = self.run(s[3], [w] if k == "apply" else args, exc)
			except Raised as e:
				if e.args[0] == "break":
					break
				if e.args[0] != "continue":
					raise
		return st


@kind
def shcontrol(r):
	"""sh-std(1)'s if, while, for, apply, and, or, !, fn, raise and rescue"""
	c = Control(r)
	c.bodies, t, c.out = {}, "load std\nfn st {echo '<'^$\"status^'>'}\n", []
	for i in range(r.randint(0, 2)):
		c.bodies["f%d" % i] = c.block(1)
		t += "fn f%d %s\n" % (i, c.text(c.bodies["f%d" % i]))
		c.fns.append("f%d" % i)
	b = c.block(3)
	t += c.text(b) + "\nst\n"
	try:
		c.out.append("<%s>" % c.run(b, [], None))
	except Raised:
		pass
	return Case(t, want="".join(l + "\n" for l in c.out).encode())


@kind
def shf2ccmds(r):
	"""sh-file2chan(1): a file served by commands of each sort, read and written"""
	name = "/chan/f2c%d" % r.randrange(1 << 30)
	d = r.choice(["", "x", "hello", "héllo €", "a b\nc", word(r, 40, .1, .2)])
	b = d.encode()
	fail = {"raise oops", "rerror nope", "", "rread -1 x", "rread 1x x", "rread 99999999999 x", "rwrite", "echo ${rget data}", "echo ${rget nosuch}"}
	rd = r.choice(["rread " + q(d), "rreadone " + q(d), "echo -n %s | putrdata" % q(d), "rread $tag " + q(d), "rread ${rget offset}", "rread ${rget count}",
		"rblock; {rread $tag %s}&" % q(d), "rescue '*' {rread %s} {raise x}" % q(d)] + sorted(fail))
	wr = r.choice(["got=${rget data}", "got=${rget data}; rwrite", "got=${rget data}; rwrite $tag", "raise oops", "rerror nope", "rread x", "putrdata < /dev/null"])
	form = r.choice(["{%s}", "{%s}", "'{%s}'"])
	quoted = lambda c: form % (c.replace("'", "''") if form[0] == "'" else c)
	t = ["load std file2chan", "got=()", "file2chan %s %s %s" % (name, quoted(rd), quoted(wr))]
	want = b""
	for _ in range(r.randint(1, 5)):
		if r.random() < .6:
			n = r.choice([1, 3, 100, 8192])
			at = r.choice([0, 0, 1, 4])
			t.append("if {read -o %d %d < %s} {echo Y} {echo N}" % (at, n, name))
			if rd in fail:
				got = b""
			elif rd.startswith("rreadone"):
				got = b[at:at + n]
			elif rd.endswith("offset}"):
				got = b"%d" % at
			elif rd.endswith("count}"):
				got = (b"%d" % n)[:n]
			else:
				got = b[:n]
			want += got + (b"Y\n" if got else b"N\n")
		else:
			w = word(r, 9, .1, .2)
			t.append("if {echo -n %s > %s} {echo Y} {echo N}" % (q(w), name))
			want += b"Y\n" if wr.startswith("got") else b"N\n"
	t.append("kill $apid")
	return Case("\n".join(t), want=want)


@kind
def shcsv(r):
	"""sh-csv(1): a table read by getcsv, and written by ${csv} and read again"""
	t, s = [], ""
	for _ in range(r.randint(1, 4)):
		l = ["".join(r.choice(["a", "b", " ", ",", '"', "\n", "\r", "é", "'", "{", "\\"]) for _ in range(r.randint(0, 5))) for _ in range(r.randint(1, 4))]
		t.append(l)
		s += ",".join('"' + f.replace('"', '""') + '"' if any(c in f for c in '",\n\r') or r.random() < .2 else f for f in l) + r.choice(["\n", "\r\n"])
	if r.random() < .3 and s[-2:] == '"\n':
		s = s[:-1]
	want = "".join("".join("<%s>" % f for f in l) + ".\n" for l in t).encode()
	show = "getcsv {for i in $line {echo -n '<'^$i^'>'}; echo .}"
	return Case("load std csv; %s < t; getcsv {echo ${csv $line}} < t > u; %s < u" % (show, show), {"t": s.encode()}, want=want + want, ok=True)
