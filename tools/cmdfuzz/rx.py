#
# rx.py -- regexp(6) as its manual page has it, for tools/cmdfuzz: random
# expressions, and a matcher that is slow and plainly right.
#
# An expression is a tree: ("ch", c), ("any",), ("set", neg, [(lo, hi)...]),
# ("bol",), ("eol",), ("cat", [..]), ("alt", [..]), ("rep", op, x),
# ("grp", n, x). match() finds every way the tree can match and takes the
# leftmost longest; a group's text is given only when every longest way
# gives it the same text (Ambiguous otherwise: two right answers).
#

META = ".*+?[]()|\\^$"


class Ambiguous(Exception):
	pass


class TooMany(Exception):
	pass


def gen(r, alpha, depth=3, groups=None, anchors=True):
	"""A random tree; groups is a list whose length counts the groups."""
	if groups is None:
		groups = []
	k = r.random()
	if depth <= 0 or k < .35:
		k = r.random()
		if k < .6:
			return ("ch", r.choice(alpha))
		if k < .72:
			return ("any",)
		if k < .9 or not anchors:
			rs = []
			for _ in range(r.randint(1, 3)):
				a, b = sorted((r.choice(alpha), r.choice(alpha)))
				if r.random() < .6:
					b = a
				rs.append((a, b))
			return ("set", r.random() < .4, rs)
		return ("bol",) if r.random() < .5 else ("eol",)
	if k < .65:
		return ("cat", [gen(r, alpha, depth - 1, groups, anchors) for _ in range(r.randint(2, 4))])
	if k < .78:
		return ("alt", [gen(r, alpha, depth - 1, groups, anchors) for _ in range(r.randint(2, 3))])
	if k < .92:
		x = gen(r, alpha, depth - 1, groups, anchors)
		if x[0] in ("bol", "eol"):
			return x
		return ("rep", r.choice("*+?"), x)
	groups.append(None)
	n = len(groups)
	return ("grp", n, gen(r, alpha, depth - 1, groups, anchors))


def esc(c, extra=""):
	if c == "\n":
		return "\\n"
	return "\\" + c if c in META + extra else c


def text(x, extra="", top=True):
	"""The expression in regexp(6)'s notation, numbering its groups as written:
	parentheses text() must add count too, so gen's numbers are redone."""
	count = [0]

	def cls(c):
		return "\\" + c if c in "-]^\\" + extra else c

	def go(x, ctx):
		k = x[0]
		if k == "ch":
			return esc(x[1], extra), x
		if k == "any":
			return ".", x
		if k == "bol":
			return "^", x
		if k == "eol":
			return "$", x
		if k == "set":
			s = "[^" if x[1] else "["
			for a, b in x[2]:
				s += cls(a) if a == b else cls(a) + "-" + cls(b)
			return s + "]", x
		if k == "grp":
			count[0] += 1
			n = count[0]
			s, y = go(x[2], 0)
			return "(" + s + ")", ("grp", n, y)
		wrap = (k == "alt" and ctx > 0) or (k == "cat" and ctx > 1) or (k == "rep" and ctx > 1)
		if wrap:
			count[0] += 1
			n = count[0]
		if k == "alt":
			ps = [go(y, 0 if i == len(x[1]) - 1 else 0.5) for i, y in enumerate(x[1])]
			s, y = "|".join(p[0] for p in ps), ("alt", [p[1] for p in ps])
		elif k == "cat":
			ps = [go(y, 1) for y in x[1]]
			s, y = "".join(p[0] for p in ps), ("cat", [p[1] for p in ps])
		else:
			p = go(x[2], 2)
			s, y = p[0] + x[1], ("rep", x[1], p[1])
		if wrap:
			return "(" + s + ")", ("grp", n, y)
		return s, y

	return go(x, 0)


def match(x, s, start=0, fold=False, bolat=0):
	"""(beg, end, caps) of the leftmost longest match from start, or None.
	caps is a function: caps(n) is (b, e), None if unset, or raises."""
	steps = [0]
	if fold:
		s = "".join(c.lower() if c.isascii() else c for c in s)

	def one(x, i):
		if i >= len(s):
			return False
		c = s[i]
		if x[0] == "any":
			return c != "\n"
		if x[0] == "ch":
			return c == low(x[1])
		hit = any(low(a) <= c <= low(b) for a, b in x[2])
		return (not hit and c != "\n") if x[1] else hit

	def low(c):
		return c.lower() if fold and c.isascii() else c

	# ends without groups first: memoized sets of ends
	memo = {}

	def ends(x, i):
		k = (id(x), i)
		if k in memo:
			return memo[k]
		t = x[0]
		if t in ("ch", "any", "set"):
			r = {i + 1} if one(x, i) else set()
		elif t == "bol":
			r = {i} if i == bolat else set()
		elif t == "eol":
			r = {i} if i == len(s) else set()
		elif t == "cat":
			r = {i}
			for y in x[1]:
				r = set().union(*[ends(y, j) for j in r]) if r else r
		elif t == "alt":
			r = set().union(*[ends(y, i) for y in x[1]])
		elif t == "grp":
			r = ends(x[2], i)
		else:
			r = {i} if x[1] in "*?" else set()
			new = ends(x[2], i)
			r |= new
			if x[1] != "?":
				todo = list(new)
				while todo:
					for e in ends(x[2], todo.pop()):
						if e not in r:
							r.add(e)
							todo.append(e)
		memo[k] = r
		return r

	def ways(x, i, caps):
		"""every (end, caps), for the groups"""
		steps[0] += 1
		if steps[0] > 20000:
			raise TooMany()
		t = x[0]
		if t == "cat":
			def seq(l, i, caps):
				if not l:
					yield i, caps
					return
				for e, c in ways(l[0], i, caps):
					yield from seq(l[1:], e, c)
			yield from seq(x[1], i, caps)
		elif t == "alt":
			for y in x[1]:
				yield from ways(y, i, caps)
		elif t == "grp":
			for e, c in ways(x[2], i, caps):
				yield e, {**c, x[1]: (i, e)}
		elif t == "rep":
			if x[1] in "*?":
				yield i, caps
			for e, c in ways(x[2], i, caps):
				if x[1] == "?" or e == i:
					yield e, c
				else:
					yield from ways(("rep", "*", x[2]), e, c)
		else:
			for e in ends(x, i):
				yield e, caps

	for b in range(start, len(s) + 1):
		es = ends(x, b)
		if es:
			e = max(es)

			def caps(n, b=b, e=e):
				if n == 0:
					return b, e
				got = set(c.get(n) for f, c in ways(x, b, {}) if f == e)
				if len(got) != 1:
					raise Ambiguous()
				return got.pop()
			return b, e, caps
	return None
