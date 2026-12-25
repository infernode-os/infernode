#
# sam.py -- wm/sam's command language (sam(1)), run by its engine with no
# window (tests/samprobe.b), against a model written from the manual page:
# a command's changes are addressed in the text as it was when it began and
# made together when it ends.  The text there is at the end, with dot marked
# in it, is what is compared.
#

import rx
from common import Case, kind

PROBE = "/tests/samprobe.dis in cmd"
ALPHA = "aab \n"


class Err(Exception):
	pass


def find(x, s, start, stop, back=False, addr=False):
	"""the leftmost longest match of x in s from start, ending by stop; back:
	the one that ends last, by start, and begins first.  As Plan 9's, it
	does not begin a match at stop, so that ,s/^/> /g leaves alone what
	follows the last newline, nor end one at 0 going back; and a newline
	at stop is not seen by $"""
	memo = {}

	def ends(x, i):
		k = (id(x), i)
		if k not in memo:
			memo[k] = ends1(x, i)
		return memo[k]

	def ends1(x, i):
		t = x[0]
		if t in ("ch", "any", "set"):
			if i >= stop:
				return set()
			c = s[i]
			if t == "ch":
				hit = c == x[1]
			elif t == "any":
				hit = c != "\n"
			else:
				hit = any(a <= c <= b for a, b in x[2])
				if x[1]:
					hit = not hit and c != "\n"
			return {i + 1} if hit else set()
		if t == "bol":
			return {i} if i == 0 or s[i - 1] == "\n" else set()
		if t == "eol":
			return {i} if i == len(s) or s[i] == "\n" and (back or i < stop) else set()
		if t == "cat":
			r = {i}
			for y in x[1]:
				r = {e for j in r for e in ends(y, j)}
			return r
		if t == "alt":
			return {e for y in x[1] for e in ends(y, i)}
		if t == "grp":
			return ends(x[2], i)
		new = ends(x[2], i)
		r = set(new) | ({i} if x[1] in "*?" else set())
		todo = list(new) if x[1] != "?" else []
		while todo:
			for e in ends(x[2], todo.pop()):
				if e not in r:
					r.add(e)
					todo.append(e)
		return r

	if back:
		l = [(e, -b) for b in range(start + 1) for e in ends(x, b) if 0 < e <= start]
		return (-max(l)[1], max(l)[0]) if l else None
	for b in range(start, stop + (start == stop and not addr)):
		r = ends(x, b)
		if r:
			return b, max(r)
	return None


class Sam:
	def __init__(self, text):
		self.t, self.dot, self.mark = text, (0, 0), (0, 0)
		self.undo, self.redo = [], []
		self.log, self.last = [], None

	def matches(self, x, q0, q1, op):
		p, l = q0, []
		while p <= q1:
			m = find(x, self.t, p, q1)
			if m is None:
				break
			if m[0] == m[1]:
				if m[0] == op:
					p += 1
					continue
				p = m[1] + 1
			else:
				p = m[1]
			l.append(m)
			op = m[1]
		return l

	def line(self, n, q, sign):
		t = self.t
		if sign >= 0:
			if n == 0:
				if sign == 0 or q[1] == 0:
					return 0, 0
				a, p = q[1], q[1] - 1
			else:
				if sign == 0 or q[1] == 0:
					p, k = 0, 1
				else:
					p = q[1]
					k = int(t[p - 1] == "\n")
				while k < n:
					if p >= len(t):
						raise Err()
					k += t[p] == "\n"
					p += 1
				a = p
			e = t.find("\n", p)
			return a, len(t) if e < 0 else e + 1
		p = q[0]
		if n == 0:
			e = p
		else:
			# back over n-1 newlines, to the end of the line before that
			k = 0
			while k < n:
				if p == 0:
					k += 1
					if k != n:
						raise Err()
				elif t[p - 1] == "\n":
					k += 1
					if k != n:
						p -= 1
				else:
					p -= 1
			e = p
			if p > 0:
				p -= 1
		return t.rfind("\n", 0, p) + 1, e

	def simple(self, l, q):
		"""l: (sign, kind, value)..."""
		for sign, k, v in l:
			if k == "l":
				q = self.line(v, q, sign)
			elif k == "#":
				p = v if sign == 0 else q[1] + v if sign > 0 else q[0] - v
				if not 0 <= p <= len(self.t):
					raise Err()
				q = p, p
			elif k == ".":
				q = self.dot
			elif k == "$":
				q = len(self.t), len(self.t)
			elif k == "'":
				q = self.mark
			elif k == "/":
				p = q[1]
				n = len(self.t)
				m = find(v, self.t, p, n, addr=True) or find(v, self.t, 0, n, addr=True)
				if m == (p, p):
					p = p + 1 if p < n else 0
					m = find(v, self.t, p, n, addr=True) or find(v, self.t, 0, n, addr=True)
				if m is None:
					raise Err()
				q = m
			elif k == "?":
				p, n = q[0], len(self.t)
				m = find(v, self.t, p, n, True) or find(v, self.t, n, n, True)
				if m == (p, p):
					p = p - 1 if p > 0 else n
					m = find(v, self.t, p, n, True) or find(v, self.t, n, n, True)
				if m is None:
					raise Err()
				q = m
		return q

	def addr(self, a, deflt="."):
		if a is None:
			return self.dot if deflt == "." else (0, len(self.t))
		if a[0] == "one":
			return self.simple(a[1], self.dot)
		_, sep, l, r = a
		x = self.simple(l, self.dot) if l is not None else (0, 0)
		if sep == ";":
			self.setdot(x)
		y = self.simple(r, self.dot) if r is not None else (len(self.t),) * 2
		if y[1] < x[0]:
			raise Err()
		return x[0], y[1]

	def setdot(self, q):
		self.dot, self.last = q, None

	def edit(self, a, b, s):
		if self.log and a < self.log[-1][1]:
			raise Err()
		if a == b and not s:
			return
		self.log.append((a, b, s))
		self.last = len(self.log) - 1

	def do(self, c):
		a, k, v = c
		if k == "{":
			q = self.addr(a)
			for x in v:
				self.setdot(q)
				self.do(x)
			return
		q = self.addr(a)
		t = self.t
		if k == "a":
			self.edit(q[1], q[1], v)
		elif k == "i":
			self.edit(q[0], q[0], v)
		elif k == "c":
			self.edit(q[0], q[1], v)
		elif k == "d":
			self.edit(q[0], q[1], "")
		elif k == "p":
			self.setdot(q)
		elif k == "k":
			self.mark = q
		elif k == "=":
			pass
		elif k in "mt":
			p = self.simple(v, self.dot)[1]
			s = t[q[0]:q[1]]
			if k == "t":
				self.edit(p, p, s)
			elif q[1] <= p:
				self.edit(q[0], q[1], "")
				self.edit(p, p, s)
			elif q[0] >= p:
				self.edit(p, p, s)
				last = self.last
				self.edit(q[0], q[1], "")
				self.last = last
			else:
				raise Err()
		elif k in "gv":
			if (find(v[0], t, q[0], q[1]) is not None) == (k == "g"):
				self.setdot(q)
				self.do(v[1])
		elif k in "xy":
			if v[0] is None:
				l, p = [], q[0]
				while p < q[1]:
					e = t.find("\n", p, q[1])
					e = q[1] if e < 0 else e + 1
					l.append((p, e))
					p = e
			else:
				l = self.matches(v[0], q[0], q[1], -1 if k == "x" else q[0])
				if k == "y":
					o = [q[0]] + [m[1] for m in l]
					l = list(zip(o, [m[0] for m in l] + [q[1]]))
			for m in l:
				self.setdot(m)
				self.do(v[1])
		elif k == "s":
			x, rhs, n, g = v
			l = self.matches(x, q[0], q[1], -1)[n - 1:]
			if not g:
				l = l[:1]
			if not l:
				raise Err()
			for m in l:
				self.edit(m[0], m[1], "".join(t[m[0]:m[1]] if y == 0 else y for y in rhs))
			self.setdot(q)

	def apply(self, log):
		out, p, inv, d = [], 0, [], 0
		for a, b, s in log:
			out += [self.t[p:a], s]
			p = b
			inv.append((a + d, a + d + len(s), self.t[a:b]))
			d += len(s) - (b - a)
		self.t = "".join(out) + self.t[p:]
		return inv

	def where(self, q, end):
		d = 0
		for a, b, s in self.log:
			if a > q or a == q and not end:
				break
			if b > q:
				return a + d
			d += len(s) - (b - a)
		return q + d

	def command(self, c):
		if c[1] == "u":
			for _ in range(abs(c[2])):
				frm, to = (self.undo, self.redo) if c[2] > 0 else (self.redo, self.undo)
				if frm:
					to.append(self.apply(frm.pop()))
			self.dot = self.mark = None
			return True
		self.log, self.last = [], None
		try:
			self.do(c)
		except Err:
			return False
		if self.log:
			dot, mark = [(self.where(a, False), self.where(b, True)) if q else None for q in (self.dot, self.mark) for a, b in [q or (0, 0)]]
			inv = self.apply(self.log)
			self.undo.append(inv)
			self.redo = []
			self.dot, self.mark = dot if self.last is None else inv[self.last][:2], mark
		return True


def empty(x):
	"""can x match nothing?"""
	if x[0] in ("cat", "alt"):
		return (all if x[0] == "cat" else any)(empty(y) for y in x[1])
	if x[0] == "rep":
		return x[1] != "+" or empty(x[2])
	return empty(x[2]) if x[0] == "grp" else x[0] in ("bol", "eol")


def looped(x):
	"""nothing, repeated: sam's matcher goes round it until its list is full"""
	if x[0] == "rep":
		return x[1] != "?" and empty(x[2]) or looped(x[2])
	if x[0] == "grp":
		return looped(x[2])
	return x[0] in ("cat", "alt") and any(looped(y) for y in x[1])


def pat(r):
	s, t = "", ("rep", "*", ("bol",))	# for the loop
	while looped(t):
		s, t = rx.text(rx.gen(r, ALPHA + "é🚀"[:r.choice([0, 0, 1, 2])], 2), "/")
	return "/" + s.replace("\n", "\\n") + "/", t


def simple(r, m, rel=True):
	"""(written, parts)"""
	n = m.t.count("\n") + 1
	k = r.random()
	if not rel or k < .6:
		w, l = r.choice([
			lambda: (lambda i: (str(i), [(0, "l", i)]))(r.randint(0, n)),
			lambda: (lambda i: ("#%d" % i, [(0, "#", i)]))(r.randint(0, len(m.t) + (r.random() < .1))),
			lambda: ("$", [(0, "$", 0)])])()
	elif k < .7:
		w, l = (".", [(0, ".", 0)])
	elif k < .75 and m.mark:
		w, l = ("'", [(0, "'", 0)])
	elif k < .9:
		w, x = pat(r)
		l = [(0, "/", x)]
		if r.random() < .3 and "?" not in w:
			w, l = "?" + w[1:-1] + "?", [(0, "?", x)]
	else:
		w, l = "", []
	if not l or r.random() < .25:
		sign = r.choice([1, -1])
		c = "+-"[sign < 0]
		k = r.random()
		if k < .5:
			i = r.randint(1, 2)
			w, l = w + c + (str(i) if i > 1 else ""), l + [(sign, "l", i)]
		elif k < .6:
			w, l = w + c + "0", l + [(sign, "l", 0)]
		elif k < .9 or sign < 0:
			i = r.randint(0, 4)
			w, l = w + c + "#%d" % i, l + [(sign, "#", i)]
		else:
			p, x = pat(r)
			w, l = w + c + p, l + [(sign, "/", x)]
	return w, l


def addr(r, m, top):
	k = r.random()
	rel = m.dot is not None or not top
	if rel and k < (.25 if top else .7):
		return "", None
	if k < .75:
		w, l = simple(r, m, rel)
		return w, ("one", l)
	if k < .85:
		return ",", ("two", ",", None, None)
	(w, l), (x, y) = simple(r, m, rel), simple(r, m, rel)
	sep = r.choice(",,,;")
	return w + sep + x, ("two", sep, l, y)


def txt(r):
	s = "".join(r.choice("aXY é🚀\n") for _ in range(r.randint(0, 4)))
	return "/" + s.replace("\n", "\\n") + "/", s


def command(r, m, depth=0):
	"""(written, its last newline left out, parsed)"""
	ks = "aaiccddsssskmt=p" + ("xxxxygv{" if depth < 2 else "") + ("uuu" if not depth else "")
	k = r.choice(ks)
	if k == "u":
		n = r.choice([1, 1, 2, -1, -1, -2])
		return "u" + (str(n) if n != 1 else ""), (None, k, n)
	w, a = addr(r, m, not depth)
	if k in "aic":
		x, s = txt(r)
		if r.random() < .2 and not depth:
			s = "".join(r.choice(["a", ".x", "", " .", "é"]) + "\n" for _ in range(r.randint(0, 2)))
			x = "\n" + s + "."
		return w + k + x, (a, k, s)
	if k in "dkp=":
		return w + k, (a, k, None)
	if k in "mt":
		x, l = simple(r, m, not (m.dot is None and not depth))
		return w + k + x, (a, k, l)
	if k == "s":
		x, t = pat(r)
		rhs = [r.choice([0, 0, "a", "X", "\n", "&", "é", "\\"]) for _ in range(r.randint(0, 3))]
		y = "".join({0: "&", "\n": "\\n", "&": "\\&", "\\": "\\\\"}.get(c, c) for c in rhs)
		n, g = r.choice([0, 0, 0, 1, 2, 3]), r.random() < .5
		return w + "s" + (str(n) if n else "") + x + y + "/" + "g" * g, (a, k, (t, rhs, n or 1, g))
	if k == "{":
		l = [command(r, m, depth + 1) for _ in range(r.randint(0, 3))]
		return w + "{\n" + "".join(x + "\n" for x, _ in l) + "}", (a, k, [y for _, y in l])
	x, t = pat(r)
	if k == "x" and r.random() < .2:
		x, t = "", None
	c, s = command(r, m, depth + 1)
	return w + k + x + " " + c, (a, k, (t, s))


@kind
def sam(r):
	"""wm/sam: random commands, the text they leave and where dot is"""
	t = "".join(r.choice("aaabbb  \n\né🚀X") for _ in range(r.randint(0, 40)))
	m = Sam(t)
	l = []
	for _ in range(r.randint(1, 8)):
		w, c = command(r, m)
		l.append(w + "\n")
		m.command(c)
		if len(m.t) > 4000:
			return None
	if m.dot is None:
		l.append(",p\n")
		m.command((("two", ",", None, None), "p", None))
	l.append("{\ni/«/\na/»/\n}\n")
	m.command((None, "{", [(None, "i", "«"), (None, "a", "»")]))
	return Case(PROBE, {"in": t.encode(), "cmd": "\1".join(l).encode()}, want=m.t.encode())
