#
# edmodel.py -- ed(1) as its manual page describes it (which is not Unix
# ed), for tools/cmdfuzz: random scripts, and the model that runs them.
# A script is made while it is run, so that most of its addresses are ones
# there are; an error skips the rest of a script that is a file, and nothing
# of one that comes down a pipe.
#

import rx
from common import Case, Skip, q

ALPHA = "abc"


class Err(Exception):
	def __init__(self, s=""):
		self.s = s


class Quit(Exception):
	pass


class Line:
	def __init__(self, s):
		self.s, self.g = s, False


class Ed:
	def __init__(self, files, quiet):
		self.files, self.quiet = files, quiet
		self.out = []
		self.l, self.dot, self.marks, self.sub = [], 0, {}, None
		self.changed, self.file, self.re = False, None, None
		self.browse, self.bfmt = 20, ("", False)

	def show(self, a, b, how=""):
		if not 1 <= a <= b <= len(self.l):
			raise Err()
		for i in range(a, b + 1):
			s = self.l[i - 1].s
			if "l" in how:
				if len(s) > 10:
					raise Skip()	# folding: the page is not exact
				e = {"\b": "\\b", "\t": "\\t", "\\": "\\\\"}
				s = "".join(e.get(x) or (x if " " <= x <= "~" else "\\x%04x" % ord(x)) for x in s) + ("\\n" if s.endswith(" ") else "")
			self.out.append(("%d\t" % i if "n" in how else "") + s)
		self.dot = b

	def count(self, n):
		if not self.quiet:
			self.out.append(str(n))

	def read(self, name, at, new):
		if name not in self.files:
			raise Err(name)
		t = self.files[name].decode("utf-8", "replace")
		ls = t.split("\n")
		if ls[-1] == "":
			ls.pop()
		else:
			self.out.append("'\\n' appended")
		was = self.changed or len(self.l) > 0
		self.insert(at, [Line(x) for x in ls])
		self.changed = was and not new
		self.count(sum(len(x) + 1 for x in ls))

	def insert(self, at, ls):
		self.l[at:at] = ls
		self.dot = at + len(ls)
		if ls:
			self.changed = True

	def delete(self, a, b):
		del self.l[a - 1:b]
		self.dot = min(a, len(self.l))
		self.changed = True

	def change(self, i, new):
		for k in self.marks:
			if self.marks[k] is self.l[i - 1]:
				self.marks[k] = new
		self.l[i - 1] = new
		self.changed = True

	def match(self, i):
		return i > 0 and rx.match(self.re, self.l[i - 1].s) is not None

	def subst(self, a, b, nth, rhs, every, inglob):
		hit = False
		while a <= b:
			s = self.l[a - 1].s
			new, pos, start, last, n, done = "", 0, 0, -1, nth, False
			while start <= len(s):
				m = rx.match(self.re, s, start)
				if m is None:
					break
				x, y, caps = m
				if x == y == last:
					start, last = x + 1, -1
					continue
				start = last = y
				n -= 1
				if n > 0:
					continue
				new += s[pos:x]
				for c in rhs:
					if isinstance(c, int):
						try:
							p = caps(c) if c else (x, y)
						except (rx.Ambiguous, rx.TooMany):
							raise Skip()
						new += s[p[0]:p[1]] if p else ""
					else:
						new += c
				pos, done = y, True
				if not every:
					break
			if done:
				hit = True
				ls = [Line(x) for x in (new + s[pos:]).split("\n")]
				self.sub = (ls[0], self.l[a - 1])
				self.change(a, ls[0])
				self.insert(a, ls[1:])
				a += len(ls) - 1
				b += len(ls) - 1
			a += 1
		if not hit and not inglob:
			raise Err()

	def addr(self, terms):
		"""One address, a list of what it is made of; None: none was given"""
		if not terms:
			return None
		n = len(self.l)
		for i, t in enumerate(terms):
			k = t[0]
			if k == "n":
				a = t[1]
			elif k == ".":
				a = self.dot
			elif k == "$":
				a = n
			elif k == "+":
				a = (self.dot if i == 0 else a) + t[1]
			elif k == "'":
				a = next((j + 1 for j, x in enumerate(self.l) if x is self.marks.get(t[1])), -1)
			else:
				if t[1] is not None:
					self.re = t[1]
				if self.re is None:
					raise Err()
				d = 1 if k == "/" else -1
				a = b = self.dot
				while True:
					a = (a + d) % (n + 1)
					if self.match(a):
						break
					if a == b:
						raise Err()
			if not 0 <= a <= n:
				raise Err()
		return a

	def addrs(self, ads):
		"""(first, second, given)"""
		v = []
		for sep, terms in ads:
			a = self.addr(terms)
			if sep:
				if a is None:
					a = min(1, len(self.l))
				if sep == ";":
					self.dot = a
			elif a is None and v:
				a = len(self.l)
			v.append(a)
		if v[-1] is None:
			return self.dot, self.dot, False
		return v[0], v[-1], True

	def do(self, c, inglob=False):
		"""Run a command: (addresses, letter, what else it has)"""
		ads, k, x = c
		n0 = len(self.l)
		a, b, given = self.addrs(ads)
		whole = (a, b) if given else (min(1, n0), n0)

		def check(lo=1):
			if a < lo or b > len(self.l) or a > b:
				raise Err()
		if k in tuple("aic"):
			if k == "c":
				check()
				self.delete(a, b)
				at = a - 1
			else:
				at = b
				if k == "i" and (given or n0):
					a, b, at = a - 1, b - 1, b - 1
				check(0)
			self.insert(at, [Line(s) for s in x])
		elif k == "d":
			check()
			self.delete(a, b)
			self.after(x)
		elif k in tuple("pnl"):
			self.show(a, b, k)
		elif k == "":
			if not given:
				a = b = self.dot + 1
			self.show(a, b)
		elif k == "=":
			if whole[0] > whole[1]:
				raise Err()
			self.out.append(str(whole[1]))
		elif k == "j":
			if not given:
				b += 1
			check()
			self.change(a, Line("".join(y.s for y in self.l[a - 1:b])))
			if b > a:
				self.delete(a + 1, b)
			self.dot = a
			self.after(x)
		elif k == "k":
			check()
			self.marks[x] = self.l[b - 1]
		elif k == "s":
			check()
			t, rhs, nth, every, p = x
			if t is not None:
				self.re = t
			if self.re is None:
				raise Err()
			self.subst(a, b, nth, rhs, every, inglob)
			self.after(p)
		elif k == "u":
			check()
			if self.sub is None or self.l[b - 1] is not self.sub[0]:
				raise Err()
			self.change(b, self.sub[1])
			self.dot = b
			self.after(x)
		elif k in tuple("mt"):
			check()
			to = self.addr(x)
			if k == "t":
				self.insert(to, [Line(y.s) for y in self.l[a - 1:b]])
			else:
				for y in self.l[a - 1:b]:
					y.g = False
				if a <= to <= b:
					raise Err()
				m = self.l[a - 1:b]
				del self.l[a - 1:b]
				if to > b:
					to -= len(m)
				self.l[to:to] = m
				self.dot = to + len(m)
				if to == a - 1:
					return		# they are there
			self.changed = True
		elif k in tuple("gv"):
			a, b = whole
			if a > b or n0 and a < 1:
				raise Err()
			t, sub = x
			if t is not None:
				self.re = t
			if self.re is None:
				raise Err()
			for i, y in enumerate(self.l):
				y.g = a <= i + 1 <= b and self.match(i + 1) == (k == "g")
			for _ in range(200):
				i = next((i for i, y in enumerate(self.l) if y.g), None)
				if i is None:
					return
				self.l[i].g = False
				self.dot = i + 1
				for y in sub:
					self.do(y, True)
			raise Skip()
		elif k == "b":
			check()
			n, back, how = x
			if n:
				self.browse = n
			if back:
				a = max(1, b - self.browse)
			else:
				a, b = b, min(len(self.l), b + self.browse)
			self.show(a, b, how)
		elif k in ("r", "e", "E", "f"):
			if k != "r" and given:
				raise Err()
			if k == "e" and self.changed and not self.quiet:
				self.changed = False
				raise Err()
			if k == "f":
				self.file = x or self.file
				self.out.append(self.file or "")
				return
			name = x or self.file
			if not name:
				raise Err()
			if self.file is None or k != "r":
				self.file = name
			if k != "r":
				self.l, self.dot, self.marks, self.sub, self.changed = [], 0, {}, None, False
				self.read(name, 0, True)
			else:
				if a > b:
					raise Err()
				self.read(name, b if given else n0, False)
		elif k in ("w", "W", "wq"):
			a, b = whole
			if a > b or n0 and a < 1:
				raise Err()
			name = x or self.file
			if not name:
				raise Err()
			if self.file is None:
				self.file = name
			t = "".join(y.s + "\n" for y in (self.l[a - 1:b] if n0 else []))
			self.files[name] = (self.files.get(name, b"") if k == "W" else b"") + t.encode()
			self.count(len(t))
			if a <= 1 and b == n0:
				self.changed = False
			if k == "wq":
				self.quit()
		elif k in tuple("qQ"):
			if given:
				raise Err()
			if k == "Q":
				self.changed = False
			self.quit()
		else:
			raise Err()

	def after(self, p):
		if p:
			self.show(self.dot, self.dot, p)

	def quit(self):
		if self.changed and not self.quiet and self.l:
			self.changed = False
			raise Err()
		raise Quit()


def pat(r, d):
	"""(written, tree); None: the last one"""
	if r.random() < .15:
		return "", None
	s, t = rx.text(rx.gen(r, ALPHA + " é🚀"[:r.choice([1, 1, 2, 3])], 2), d)
	return s, t


def addr(r, ed):
	n, w, t = len(ed.l), "", []
	k = r.random()
	if k < .5:
		i = r.randint(0, n + (r.random() < .1))
		w, t = str(i), [("n", i)]
	elif k < .6:
		w, t = r.choice([(".", [(".",)]), ("$", [("$",)])])
	elif k < .7:
		c = r.choice(sorted(ed.marks) or "z")
		w, t = "'" + c, [("'", c)]
	elif k < .85:
		d = r.choice("/?")
		s, p = pat(r, d)
		if d == "?" and "?" in s:
			d = "/"
		w, t = d + s + d, [(d, p)]
	if not t or r.random() < .2:
		i, d = r.randint(1, 3), r.choice([1, -1])
		w += "+-"[d < 0] + (str(i) if i > 1 or r.random() < .5 else "")
		t = t + [("+", i * d)]
	return w, t


def addrs(r, ed, most):
	k = r.random()
	if most == 0 or k < .3:
		return "", [("", [])]
	if most == 1 or k < .65:
		w, t = addr(r, ed)
		return w, [("", t)]
	if k < .75:
		return ",", [(",", []), ("", [])]
	(w, t), (x, u) = addr(r, ed), addr(r, ed)
	sep = r.choice(",,;")
	return w + sep + x, [(sep, t), ("", u)]


def rhs(r, d, s, inglob):
	w, l = "", []
	ng = s.count("(") if "[" not in s and "\\" not in s else 0
	for _ in range(r.randint(0, 3)):
		k = r.random()
		if k < .2:
			w, l = w + "&", l + [0]
		elif k < .35 and ng:
			i = r.randint(1, min(9, ng))
			w, l = w + "\\%d" % i, l + [i]
		elif k < .5:
			c = r.choice("&\\" + d)
			w, l = w + "\\" + c, l + [c]
		elif k < .6 and not inglob:
			w, l = w + "\\\n", l + ["\n"]
		else:
			c = r.choice("abX é🚀\uffff")
			w, l = w + c, l + [c]
	return w, l


def command(r, ed, inglob=False):
	k = r.choice("aaicddpnl==jjkssssssuumtgvb" + "rrwWfeEqQ\n") if not inglob else r.choice("aicdpnljsssmt=k")
	if k == "\n":
		k = ""
	two = k and k in "cdpnljsmtgv=wW"
	at, ads = addrs(r, ed, 2 if two else 0 if k and k in "feEqQ" and r.random() < .95 else 1)
	after = r.choice(["", "", "", "p", "n", "l"])
	name = r.choice(["", "", "f1", "f2", "f3", "none"])
	if k and k in "aic":
		x = [r.choice(["", " ", "..", "a. ", ".\t", "ab", "🚀c", "\x00b", "é"]) for _ in range(r.randint(0, 3))]
		return at + k + "\n" + "".join(s + "\n" for s in x) + ".\n", (ads, k, x)
	if k == "k":
		x = r.choice("ab")
		return at + "k" + x + "\n", (ads, k, x)
	if k and k in "dju":
		return at + k + after + "\n", (ads, k, after)
	if k == "s":
		d = r.choice("//,|"[:3])
		s, t = pat(r, d)
		w, l = rhs(r, d, s, inglob)
		n, g = r.choice([0, 0, 0, 1, 2, 3]), r.random() < .4
		return at + "s" + (str(n) if n else "") + d + s + d + w + d + ("g" if g else "") + after + "\n", (ads, k, (t, l, n or 1, g, after))
	if k and k in "mt":
		w, t = addr(r, ed)
		return at + k + w + "\n", (ads, k, t)
	if k and k in "gv":
		s, t = pat(r, "/")
		sub = [command(r, ed, True) for _ in range(r.randint(0, 2))]
		if any(not y for y in sub):
			return None
		w = "".join(y[0] for y in sub)[:-1]
		w = w.replace("\n", "\\\n")
		return at + k + "/" + s + "/" + w + "\n", (ads, k, (t, [y[1] for y in sub] or [([("", [])], "p", None)]))
	if k == "b":
		n, back = r.choice([0, 1, 2, 5]), r.choice(["", "+", "-"])
		return at + k + back + (str(n) if n else "") + "\n", (ads, k, (n, back == "-", ""))
	if k == "w" and r.random() < .2:
		k = "wq"
	if k and k in "rewWqfE":
		if k == "q" or k == "Q":
			return at + k + "\n", (ads, k, None)
		if name == "none" and k[0] in "wW":
			name = "f4"
		return at + k + (" " + name if name else "") + "\n", (ads, k, name)
	return at + k + "\n", (ads, k, None)


def case(r):
	names = ["f1", "f2", "f3"]
	files = {n: "".join("".join(r.choice("aaabbc \té🚀"[:10 if r.random() < .3 else 7]) for _ in range(r.randint(0, 6))) + "\n"
		for _ in range(r.randint(0, 7))).encode() for n in names}
	if r.random() < .2 and files["f1"]:
		files["f1"] = files["f1"][:-1]
	first = dict(files)
	quiet, pipe = r.random() < .5, r.random() < .7
	ed = Ed(files, quiet)
	arg = r.choice(["", "f1", "f1", "f1"])
	script = ""

	def attempt(f):
		try:
			f()
		except Err as e:
			ed.out.append("?" + e.s)
			return False
		return True
	try:
		on = True
		if arg:
			ed.file = arg
			on = attempt(lambda: ed.read(arg, 0, True)) or pipe
		for _ in range(r.randint(1, 14)):
			c = command(r, ed)
			if c is None:
				continue
			script += c[0]
			if on:
				on = attempt(lambda: ed.do(c[1])) or pipe
				if c[0].count("\n") > 1 and ed.out[-1:] and ed.out[-1][:1] == "?" and pipe:
					raise Skip()	# refused, and its other lines are commands
		if ed.changed and not quiet and ed.l:
			ed.out.append("?")
	except Quit:
		pass
	except (Skip, rx.TooMany, rx.Ambiguous):
		return None
	first["in"] = script.encode()
	end = "; ".join("echo %s; cat %s" % (n, n) for n in sorted(files))
	want = "".join(x + "\n" for x in ed.out).encode() + b"".join(n.encode() + b"\n" + files[n] for n in sorted(files))
	run = "ed %s%s" % ("- " if quiet else "", arg)
	return Case(("{cat in | %s}; " % run if pipe else run + " < in; ") + end, first, want=want)
