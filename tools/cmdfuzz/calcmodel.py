#
# calcmodel.py -- calc(1) as its manual page describes it, for
# tools/cmdfuzz: random programs, and the model that runs them.
#
# A value is (number, exact): one that has been through sin or a power that
# is not whole may differ in its last figures, and a case that then asks
# whether it is whole, or equal to another, is left out.
#

import math
from common import Case, Skip

PREC = {"**": 14, "*": 13, "/": 13, "%": 13, "//": 13, "+": 12, "-": 12, "<<": 11, ">>": 11, ">": 10, ">=": 10, "<": 10, "<=": 10, "<->": 10,
	"==": 9, "!=": 9, "->": 9, "<-": 9, "&": 8, "↑": 8, "^": 7, "|": 6, "↓": 6, "&&": 5, "||": 4, "?": 3}
FUNS = {"abs": abs, "ceiling": math.ceil, "floor": math.floor, "sqrt": math.sqrt, "sin": math.sin, "cos": math.cos, "exp": math.exp, "log": math.log,
	"atan": math.atan, "cbrt": getattr(math, "cbrt", lambda x: math.copysign(abs(x) ** (1/3), x)),	# math.cbrt is Python 3.11's
	 "sign": lambda x: (x > 0) - (x < 0), "int": math.trunc, "frac": lambda x: math.modf(x)[0], "round": round, "tanh": math.tanh}
FUNS2 = {"max": max, "min": min, "atan2": math.atan2, "pow": None}
WHOLE = ("abs", "ceiling", "floor", "sign", "int", "frac", "round", "max", "min")


class Err(Exception):
	pass


class Ret(Exception):
	pass


def exact(*l):
	if not all(e for _, e in l):
		raise Skip()


def word(a):
	exact(a)
	if not abs(a[0]) < 9e18:
		raise Err()
	return math.trunc(a[0])


def power(a, b):
	x, y = a[0], b[0]
	if not math.isfinite(x) or not math.isfinite(y) or x == 0 and y < 0 or x < 0 and y != int(y):
		raise Skip()
	try:
		v = math.pow(x, y)
	except OverflowError:
		raise Skip()
	return v, a[1] and b[1] and y == int(y) and y >= 0 and abs(v) < 1 << 50 and x == int(x)


def binary(op, a, b):
	x, y = a[0], b[0]
	e = a[1] and b[1]
	if op == "+":
		return x + y, e
	if op == "-":
		return x - y, e
	if op == "*":
		return x * y, e
	if op == "/":
		if y == 0:
			if x == 0 or math.isnan(x):
				return math.nan, e
			return math.copysign(math.inf, x) * math.copysign(1, y), e
		return x / y, e
	if op == "**":
		return power(a, b)
	exact(a, b)
	if op in ("%", "//"):
		if not (math.isfinite(x) and math.isfinite(y)):
			raise Skip()
		x, y = math.trunc(x), math.trunc(y)
		if y == 0:
			raise Err()
		if abs(x) >= 1 << 53 or abs(y) >= 1 << 53:
			raise Skip()
		n = abs(x) // abs(y) * (1 if (x < 0) == (y < 0) else -1)
		return float(n if op == "//" else x - n * y), True
	if op in ("<<", ">>"):
		v = word(a)
		if not abs(y) < 200:
			raise Skip()
		n = math.trunc(y) * (1 if op == "<<" else -1)
		if n < 0:
			return float(v >> -n), True
		if abs(v << n) > 9e18:
			raise Err()
		return float(v << n), True
	if op in "&|^":
		v, w = word(a), word(b)
		return float(v & w if op == "&" else v | w if op == "|" else v ^ w), True
	if op in (">", ">=", "<", "<=", "==", "!="):
		return float({">": x > y, ">=": x >= y, "<": x < y, "<=": x <= y, "==": x == y, "!=": x != y}[op]), True
	x, y = x != 0, y != 0
	return float({"<->": x == y, "->": not x or y, "<-": x or not y, "↑": not (x and y), "↓": not (x or y)}[op]), True


class Gen:
	def __init__(self, r):
		self.r, self.fns = r, {}

	def num(self):
		r = self.r
		k = r.random()
		if k < .5:
			n = r.choice([0, 1, 1, 2, 3, 5, 7, 10, r.randint(0, 300), r.randint(0, 1 << 40)])
			return str(n), ("n", float(n))
		if k < .65:
			s = r.choice(["%d.5" % r.randint(0, 9), ".25", "3.", "0.75", "%de%d" % (r.randint(1, 9), r.randint(0, 6)), "25e-2", "0e3"])
			return s, ("n", float(s))
		if k < .8:
			b = r.choice([2, 8, 16, 36])
			ds = "0123456789abcdefghijklmnopqrstuvwxyz"[:b]
			s = "".join(r.choice(ds) for _ in range(r.randint(1, 5)))
			return "%dr%s" % (b, s if r.random() < .7 else s.upper()), ("n", float(int(s, b)))
		if k < .9:
			n = r.randint(0, 1 << 20)
			return ("0x%x", "0%o")[r.random() < .5] % n, ("n", float(n))
		# more figures than there is room for
		s = "".join(r.choice("0123456789") for _ in range(r.randint(17, 40)))
		s = s.lstrip("0") or "1"
		s = s[:r.randint(1, 3)] + "." + s
		return s, ("n", float(s))

	def expr(self, lev, d, vs):
		"""(written, tree), fit for a place that takes precedence lev"""
		r = self.r
		k = r.random()
		if d <= 0 or k < .15:
			if vs and r.random() < .5:
				v = r.choice(vs)
				return v, ("v", v)
			return self.num()
		if k < .3:
			op = r.choice("!~+-")
			s, t = self.expr(15, d - 1, vs)
			s, t, p = op + " " + s, ("u", op, t), 15
		elif k < .36:
			s, t = self.expr(17, d - 1, vs)
			s, t, p = s + "!", ("!", t), 16
		elif k < .46:
			f = r.choice(sorted(FUNS))
			s, t = self.expr(0, d - 1, vs)
			return "%s(%s)" % (f, s), ("f", f, t)
		elif k < .5:
			f = r.choice(sorted(FUNS2))
			(s, t), (w, u) = self.expr(1.5, d - 1, vs), self.expr(1.5, d - 1, vs)
			return "%s(%s, %s)" % (f, s, w), ("g", f, t, u)
		elif k < .56 and self.fns:
			f = r.choice(sorted(self.fns))
			a = [self.expr(1.5, d - 1, vs) for _ in self.fns[f][0]]
			return "%s(%s)" % (f, ", ".join(x[0] for x in a)), ("call", f, [x[1] for x in a])
		else:
			op = r.choice(sorted(PREC))
			p = PREC[op]
			if op == "?":
				a, b, c = self.expr(4, d - 1, vs), self.expr(4, d - 1, vs), self.expr(3, d - 1, vs)
				s, t = "%s ? %s : %s" % (a[0], b[0], c[0]), ("?", a[1], b[1], c[1])
			else:
				right = op == "**"
				a, b = self.expr(p + right, d - 1, vs), self.expr(p + (not right), d - 1, vs)
				sp = r.choice(["", " "]) if op in ("*", "/", "+", "**", "%", "==", "&&", "||", "^") and a[0][-1] not in "!+" and b[0][0] not in "+-!" else " "
				s, t = a[0] + sp + op + sp + b[0], ("b", op, a[1], b[1])
		if p < lev or r.random() < .05:
			s = "(" + s + ")"
		return s, t


class Run:
	def __init__(self, fns):
		self.vars, self.fns, self.out, self.steps = {}, fns, [], 0

	def ev(self, t, env):
		self.steps += 1
		if self.steps > 5000:
			raise Skip()
		k = t[0]
		if k == "n":
			return t[1], True
		if k == "v":
			return env.get(t[1]) or self.vars.get(t[1], (0.0, True))
		if k == "u":
			a = self.ev(t[2], env)
			if t[1] == "!":
				exact(a)
				return float(a[0] == 0), True
			if t[1] == "~":
				return float(~word(a)), True
			return (-a[0] if t[1] == "-" else a[0]), a[1]
		if k == "!":
			a = self.ev(t[1], env)
			exact(a)
			if a[0] < 0 or not a[0] <= 1e9 or a[0] != int(a[0]):
				raise Skip()	# gamma's figures are the host's
			return (float(math.factorial(int(a[0]))) if a[0] <= 170 else math.inf), a[0] < 20
		if k == "f":
			a = self.ev(t[2], env)
			if t[1] in WHOLE:
				exact(a)
			if not abs(a[0]) < 1e15 or t[1] in ("exp",) and a[0] > 700 or t[1] == "log" and a[0] <= 0 or t[1] == "sqrt" and a[0] < 0:
				raise Skip()
			return float(FUNS[t[1]](a[0])), t[1] in WHOLE
		if k == "g":
			a, b = self.ev(t[2], env), self.ev(t[3], env)
			if t[1] == "pow":
				return power(a, b)[0], False
			if math.isnan(a[0]) or math.isnan(b[0]):
				raise Skip()
			if t[1] == "atan2":
				return math.atan2(a[0], b[0]), False
			exact(a, b)
			return FUNS2[t[1]](a[0], b[0]), True
		if k == "call":
			ps, body = self.fns[t[1]]
			return self.ev(body, dict(zip(ps, [self.ev(a, env) for a in t[2]])))
		if k == "?":
			a = self.ev(t[1], env)
			exact(a)
			return self.ev(t[2] if a[0] != 0 else t[3], env)
		op = t[1]
		a = self.ev(t[2], env)
		if op in ("&&", "||"):
			exact(a)
			if (a[0] != 0) == (op == "||"):
				return a
			return self.ev(t[3], env)
		return binary(op, a, self.ev(t[3], env))

	def line(self, f):
		"""One line of the program: what it prints before an error is printed"""
		try:
			f()
		except Err:
			self.out.append(None)


def case(r):
	g = Gen(r)
	run = Run(g.fns)
	vs = ["x", "y", "z", "α"]
	src = ["x = y = z = α = 0"]	# one first seen in a function would be its own
	d = r.randint(1, 4)

	def show(t, env={}):
		run.out.append(run.ev(t, env))
	try:
		for _ in range(r.randint(1, 8)):
			k = r.random()
			if k < .5:
				s, t = g.expr(1.5, d, vs)
				src.append(s + r.choice(["", ";", " # it"]))
				run.line(lambda: show(t))
			elif k < .7:
				v, op = r.choice(vs), r.choice(["=", "=", "+=", "-=", "*=", "|=", "**=", "//="])
				s, t = g.expr(2, d, vs)
				src.append("%s %s %s" % (v, op, s))
				if op != "=":
					t = ("b", op[:-1], ("v", v), t)

				def put():
					run.vars[v] = run.ev(t, {})
				run.line(put)
			elif k < .8:
				f = "fgh"[len(g.fns)] if len(g.fns) < 3 else None
				if f is None:
					continue
				ps = r.sample(["a", "b", "x"], r.randint(1, 3))
				s, t = g.expr(1.5, d, ps + ["y"])
				g.fns[f] = ps, t
				src.append("fn %s(%s){%sreturn %s;%s}" % (f, ", ".join(ps), r.choice(["", " ", "\n"]), s, r.choice(["", "\n"])))
			elif k < .9:
				(s, t), (w, u), (z, q) = g.expr(1.5, 1, vs), g.expr(1.5, d, vs), g.expr(1.5, d, vs)
				src.append("if(%s) print %s, \"\\n\" else { print %s, \"\\n\" }" % (s, w, z))

				def cond():
					a = run.ev(t, {})
					exact(a)
					show(u if a[0] != 0 else q)
				run.line(cond)
			else:
				n, v = r.randint(0, 4), r.choice(vs)
				s, t = g.expr(1.5, d, vs)
				src.append(r.choice(["for(%s = 0; %s < %d; %s++) print %s, \"\\n\"" % (v, v, n, v, s),
					"%s = 0; while(%s < %d) { print %s, \"\\n\"; %s += 1 }" % (v, v, n, s, v)]))

				def loop():
					for i in range(n):
						run.vars[v] = float(i), True
						show(t)
					run.vars[v] = float(n), True
				run.line(loop)
	except (Skip, OverflowError, RecursionError):
		return None
	want = run.out

	def check(res):
		l = res.out.decode("utf-8", "replace").split("\n")[:-1]
		if len(l) != len(want):
			return "%d lines, not %d: %r" % (len(l), len(want), want)
		for s, w in zip(l, want):
			if w is None:
				if not s.startswith("error: "):
					return "%r is not an error" % s
				continue
			try:
				v = float(s.replace("Infinity", "inf"))
			except ValueError:
				return "%r, not %r" % (s, w[0])
			if math.isnan(w[0]) and math.isnan(v) or v == w[0]:
				continue
			if not math.isclose(v, w[0], rel_tol=1e-14 if w[1] else 1e-9, abs_tol=0 if w[1] else 1e-9):
				return "%r, not %r" % (s, w[0])
		return None
	return Case("calc" if r.random() < .8 else "calc in", {"in": ("\n".join(src) + r.choice(["\n", ""])).encode()}, check=check)
