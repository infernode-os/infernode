#
# radix.py -- fc(1), against Python's arithmetic, and unicode(1).
#

import math
from fractions import Fraction

from common import Case, kind, q

LO, HI = -1 << 63, (1 << 63) - 1


class Bad(Exception):
	pass


def big(v):
	"""a real as the integer operations take it"""
	if v != v or v in (math.inf, -math.inf) or not LO <= v <= HI:
		raise Bad
	n = math.floor(abs(Fraction(v)) + Fraction(1, 2))
	return -n if v < 0 else n


def wrap(n):
	return (n - LO) % (1 << 64) + LO


def digits(n, b):
	s = ""
	while n or not s:
		s = "0123456789abcdefghijklmnopqrstuvwxyz"[n % b] + s
		n //= b
	return s


def number(r):
	"""an operand as it is written, and its value"""
	n = r.choice([r.randint(0, 9), r.randint(0, 300), r.randint(0, 300), r.randrange(1 << 32), r.randrange(1 << 63), HI, 1 << 31, 1 << 53])
	k = r.random()
	sign = r.choice([1, 1, 1, -1])
	m = "-" if sign < 0 else ""
	if k < .4:
		return m + str(n), float(sign * n)
	if k < .55:
		x = r.choice(["%.3f" % r.uniform(0, 50), ".5", "2.5", "1e+20", "1e-7", "1.5E3", "%d.0" % (n % 1000)])
		return m + x, sign * float(x)
	if k < .6 and sign < 0:
		n = 1 << 63
	b = r.choice([2, 7, 8, 9, 10, 11, 16, 36])
	d = digits(n, b)
	if r.random() < .3:
		d = d.upper()
	pre = r.choice(["%dr" % b, "%dR" % b, {2: "0b", 8: "0", 16: "0X"}.get(b, "%dr" % b)])
	return m + pre + d, float(sign * n)


def fact(v):
	if v != v:
		return v
	if v > 170:
		return math.inf
	x = 1.0		# rounded at each step, as it is there
	for n in range(max(0, big(max(v, 0))), 0, -1):
		x *= n
	return x


def div(a, b):
	a, b = big(a), big(b)
	if b == 0:
		raise Bad
	k = abs(a) // abs(b)
	return float(wrap(k if (a < 0) == (b < 0) else -k))


def fdiv(a, b):
	if b == 0:
		if a == 0 or a != a:
			return math.nan
		return math.copysign(math.inf, a) * math.copysign(1, b)
	return a / b


def mul(a, b):
	return a * b


BIN = {
	"+": lambda a, b: a + b, "-": lambda a, b: a - b, "x": mul, "×": mul, "/": fdiv, "div": div,
	"and": lambda a, b: float(big(a) & big(b)), "or": lambda a, b: float(big(a) | big(b)), "xor": lambda a, b: float(big(a) ^ big(b)),
	"shl": lambda a, b: float(wrap(big(a) << (big(b) & 63))), "shr": lambda a, b: float(big(a) >> (big(b) & 63)),
	"copysign": math.copysign,
}


def _mod(a, b):
	a, b = big(a), big(b)
	if b == 0:
		raise Bad
	k = abs(a) % abs(b)
	return float(-k if a < 0 else k)


BIN["%"] = _mod
UN = {"_": lambda a: -a, "not": lambda a: float(~big(a)), "!": fact, "fabs": abs, "isnan": lambda a: float(a != a),
	"floor": lambda a: a if abs(a) > 1e17 or a != a else float(math.floor(a)), "ceil": lambda a: a if abs(a) > 1e17 or a != a else float(math.ceil(a))}


@kind
def fc(r):
	"""an expression worked out in every base, and the answer read back"""
	args, st, why = [], [], False
	last = None

	def do(op):
		if len(st) < 2:
			raise Bad
		b, a = st.pop(), st.pop()
		st.append(BIN[op](a, b))
	try:
		for _ in range(r.randint(1, 12)):
			if len(st) < 2 and r.random() < .93 or r.random() < .4:
				s, v = number(r)
				args.append(s)
				st.append(v)
				continue
			op = r.choice(["b"] * 6 + ["u"] * 3 + ["swap", "dup", "rep", "sum"])
			if op == "b":
				op = r.choice(sorted(BIN))
			elif op == "u":
				op = r.choice(sorted(UN))
			args.append(op)
			if op in BIN:
				if op in ("shl", "shr") and st and not 0 <= st[-1] < 64:
					args[-1:] = ["5", op]
					st.append(5.0)
				do(op)
			elif op in UN:
				if not st:
					raise Bad
				st.append(UN[op](st.pop()))
			elif op == "swap":
				if len(st) < 2:
					raise Bad
				st[-2:] = st[:-3:-1]
			elif op == "dup":
				st.append(st[-1]) if st else 1 / 0
			elif op == "rep":
				if last not in BIN:
					raise Bad
				while len(st) > 1:
					if last in ("shl", "shr") and not 0 <= st[-1] < 64:
						return fc(r)
					do(last)
			else:
				t = 0.0
				for v in reversed(st):
					t += v
				st[:] = [t]
			last = op
	except (Bad, ZeroDivisionError):
		why = True
	base = r.choice(["", "", "-d", "-x", "-o", "-b", "-r 7", "-r36", "-r 10"])
	exact = [v for v in st if base in ("", "-d")]
	if not why and not exact:
		try:
			exact = [float(big(v)) for v in st]
			ints = [big(v) for v in st]
		except Bad:
			why = True
	line = "fc %s %s > o; echo ''^$status; fc `{cat o}" % (base, " ".join(q(x) for x in args))
	if base == "-r 10":
		line = line.replace("`{cat o}", "0")	# has no mark of its own

	def check(res):
		o = res.out.decode().split("\n")
		if why:
			return None if o[0] == "error" else "status %r for what cannot be done" % o[0]
		if o[0] != "":
			return "status %r: %r" % (o[0], res.err)

		def same(got, want):
			got = [float(x.replace("Infinity", "inf")) for x in got]
			return len(got) == len(want) and all(a == b or a != a and b != b for a, b in zip(got, want))
		w = res.files["o"].decode().split("\n")[:-1]
		if base in ("", "-d"):
			if not same(w, exact):
				return "%r, not %r" % (w, exact)
		else:
			def show(n):
				m, a = "-" if n < 0 else "", abs(n)
				if base == "-b":
					d = digits(n & (1 << 64) - 1, 2)
					return "0b" + d.zfill(-(-len(d) // 8) * 8)
				if base[:2] == "-r":
					b = int(base[2:])
					return m + ("" if b == 10 else "%dr" % b) + digits(a, b)
				return m + {"-x": "0x" + digits(a, 16), "-o": "0" + digits(a, 8).lstrip("0")}[base]
			if w != [show(n) for n in ints]:
				return "%r, not %r" % (w, [show(n) for n in ints])
			if base in ("-r 10",) or base == "-b" and any(n < 0 for n in ints):
				return None
		if not same(o[1:-1], exact):
			return "read back as %r, not %r" % (o[1:-1], exact)
	return Case(line, {}, check=check)


@kind
def unicode(r):
	"""characters to numbers, and back, and tables of them"""
	cs = [chr(r.choice([r.randint(33, 126), r.randint(0xa1, 0x24f), r.randint(0x4e00, 0x9fff), r.randint(0x1f300, 0x1f600), 0x10ffff])) for _ in range(r.randint(1, 9))]
	t = "".join(cs)
	nums = "".join("%.4x\n" % ord(c) for c in cs)
	k = r.randrange(5)
	if k == 0:
		return Case("unicode -n -- " + q(t), {}, want=nums.encode())
	if k == 1:
		return Case("unicode -t `{unicode -n -- %s}" % q(t), {}, want=t.encode())
	if k == 2:
		return Case("unicode `{unicode -n -- %s}" % q(t), {}, want="".join(c + "\n" for c in cs).encode())
	a = ord(cs[0])
	if k == 3:
		b = min(0x10ffff, a + r.choice([0, 1, 6, 7, 8, 9, 40]))
		w = "".join("%.4x %c%s" % (c, c, "\n" if c == b or (c - a) % 8 == 7 else "\t") for c in range(a, b + 1))
		return Case("unicode %x-%X" % (a, b), {}, want=w.encode())
	bad = r.choice(["%x-" % a, "%x-%x" % (a, a - 1), "41 ''", "41-42 43", "-n", "-z 41", "''", "110000", "100000041", "0x41", "41-100000042", "41-42-43", "4g", ""])
	return Case("load std; unicode %s > o; if {~ ''^$status ''} {echo success} {echo failed}" % bad, {}, want=b"failed\n")
