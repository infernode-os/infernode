#
# sedmodel.py -- sed(1) as its manual page describes it (which is not Unix
# sed), for tools/cmdfuzz: random scripts, and the model that runs them.
#

import rx
from common import Case, Skip, joinlines, q, splitlines

ALPHA = "abc"


def addr(r, last):
	k = r.random()
	if k < .4:
		n = r.randint(1, 7)
		return str(n), ("n", n)
	if k < .55:
		return "$", ("$",)
	s, t = rx.text(rx.gen(r, ALPHA + " ", 2), "/")
	return "/" + s + "/", ("re", t)


def subst(r):
	s, t = rx.text(rx.gen(r, ALPHA + " ", 2), "/")
	ng = s.count("(") - s.count("\\(") - sum(1 for _ in ())
	rep, rs = "", []
	for _ in range(r.randint(0, 3)):
		k = r.random()
		if k < .3:
			n = r.randint(0, min(ng, 9)) if "[" not in s else 0
			rep += "\\%d" % n
			rs.append(n)
		elif k < .4:
			rep += "\\n"
			rs.append("\n")
		elif k < .5:
			rep += "\\/"
			rs.append("/")
		else:
			c = r.choice("abX&é ")
			rep += c
			rs.append(c)
	g, p = r.random() < .5, r.random() < .2
	return "s/%s/%s/%s%s" % (s, rep, "g" if g else "", "p" if p else ""), ("s", t, rs, g, p)


def cmds(r, n, depth, labels):
	"""[(written, addresses, not, function)]"""
	l = []
	for _ in range(n):
		at, ads = "", []
		k = r.random()
		neg = False
		fn = r.choice("sssssddppyyqgGhHxnNDP==aicbt{ll")
		two = fn not in "aicq="
		if k < .6:
			s, a = addr(r, l)
			at, ads = s, [a]
			if two and r.random() < .4:
				s, a = addr(r, l)
				at += "," + s
				ads.append(a)
		elif fn in "qdD":
			continue	# with no address it leaves nothing to look at
		if fn == "c" and (not ads or ads[0][0] == "$"):
			continue	# the page: prints nothing there
		if ads and fn != "c" and r.random() < .15:
			neg = True
			at += "!"
		if fn == "s":
			s, f = subst(r)
		elif fn == "y":
			c = r.sample("abcdé", r.randint(1, 4))
			d = [r.choice("abcdXé") for _ in c]
			s, f = "y/%s/%s/" % ("".join(c), "".join(d)), ("y", dict(zip(c, d)))
		elif fn in "aic":
			t = r.choice(["T1", "text é", "x"])
			s, f = fn + "\\\n" + t, (fn, t)
		elif fn in "bt":
			t = r.choice(labels + [""])
			s, f = fn + (" " + t if t else ""), (fn, t)
		elif fn == "{":
			if depth >= 2:
				continue
			sub = cmds(r, r.randint(1, 3), depth + 1, [])
			s, f = "{\n" + "".join(x + "\n" for x, _ in sub) + "}", ("{", [y for _, y in sub])
		else:
			s, f = fn, (fn,)
		l.append((at + s, (ads, neg, f)))
	return l


class Quit(Exception):
	pass


def run(prog, lines, nflag, gflag):
	out, st = [], {"i": 0, "ps": "", "hs": "", "t": False, "app": []}
	active = {}
	flat = []

	def flatten(l):
		for ads, neg, f in l:
			if f[0] == "{":
				# { is a branch round the group for the lines not selected
				k = len(flat)
				flat.append(None)
				flatten(f[1])
				flat[k] = (ads, neg, ("{", len(flat)))
			else:
				flat.append((ads, neg, f))
	flatten(prog)
	labels = {f[1]: i for i, (_, _, f) in enumerate(flat) if f[0] == ":"}

	def one(a):
		if a[0] == "n":
			return st["i"] == a[1]
		if a[0] == "$":
			return st["i"] == len(lines)
		return rx.match(a[1], st["ps"]) is not None

	def sel(k, ads):
		if not ads:
			return True
		if len(ads) == 1:
			return one(ads[0])
		if active.get(k):
			b = ads[1]
			if b[0] == "n":
				if st["i"] < b[1]:
					return True
				active[k] = False
				if st["i"] == b[1]:
					return True
				# past it: the range is over; this line may begin another
			else:
				if one(b):
					active[k] = False
				return True
		if one(ads[0]):
			b = ads[1]
			active[k] = not (b[0] == "n" and b[1] <= st["i"]) and not (b[0] == "$" and st["i"] == len(lines))
			return True
		return False

	def flush():
		out.extend(st["app"])
		st["app"] = []

	def nextline():
		if st["i"] >= len(lines):
			return None
		st["i"] += 1
		st["t"] = False
		return lines[st["i"] - 1]

	fresh = True
	steps = 0
	try:
		while True:
			if fresh:
				l = nextline()
				if l is None:
					break
				st["ps"] = l
			fresh = True
			deleted = False
			k = 0
			while k < len(flat):
				steps += 1
				if steps > 3000 or len(st["ps"]) > 3000:
					raise Skip()	# a script that may not end
				ads, neg, f = flat[k]
				c = f[0]
				on = sel(k, ads) != neg
				k += 1
				if c == "{":
					if not on:
						k = f[1]
					continue
				if not on or c == ":":
					continue
				ps = st["ps"]
				if c == "s":
					new, pos, done = "", 0, False
					last = -1
					while pos <= len(ps):
						m = rx.match(f[1], ps, pos)
						if m is None:
							break
						b, e, caps = m
						if b == e and b == last:
							# an empty match just after the last match is none
							if b >= len(ps):
								break
							new += ps[b]
							pos = b + 1
							last = -1
							continue
						new += ps[pos:b]
						for x in f[2]:
							if isinstance(x, int):
								try:
									c2 = caps(x)
								except (rx.Ambiguous, rx.TooMany):
									raise Skip()
								new += ps[c2[0]:c2[1]] if c2 else ""
							else:
								new += x
						done = True
						pos = last = e
						if not (f[3] or gflag):
							break
						if b == e:
							if e < len(ps):
								new += ps[e]
							pos = e + 1
							last = -1
					if done:
						st["ps"] = new + ps[pos:]
						st["t"] = True
						if f[4]:
							out.append(st["ps"])
				elif c == "y":
					st["ps"] = "".join(f[1].get(x, x) for x in ps)
				elif c == "d":
					deleted = True
					break
				elif c == "D":
					if "\n" not in ps:
						deleted = True
						break
					st["ps"] = ps.split("\n", 1)[1]
					k = 0
				elif c == "p":
					out.append(ps)
				elif c == "P":
					out.append(ps.split("\n")[0])
				elif c == "=":
					out.append(str(st["i"]))
				elif c == "a":
					st["app"].append(f[1])
				elif c == "i":
					out.append(f[1])
				elif c == "c":
					out.append(f[1])
					deleted = True
					break
				elif c == "h":
					st["hs"] = ps
				elif c == "H":
					st["hs"] += ps
				elif c == "g":
					st["ps"] = st["hs"]
				elif c == "G":
					st["ps"] = ps + st["hs"]
				elif c == "x":
					st["ps"], st["hs"] = st["hs"], ps
				elif c == "q":
					if not nflag:
						out.append(ps)
					flush()
					raise Quit()
				elif c == "n":
					if not nflag:
						out.append(ps)
					flush()
					l = nextline()
					if l is None:
						deleted = True
						break
					st["ps"] = l
				elif c == "N":
					flush()
					l = nextline()
					if l is None:
						deleted = True
						break
					st["ps"] = ps + "\n" + l
				elif c == "l":
					if len(ps) > 11:	# folding: the page is not exact
						raise Skip()
					e = {"\b": "\\b", "\n": "\\n", "\r": "\\r", "\t": "\\t", "\\": "\\\\"}
					s = "".join(e.get(x) or (x if " " <= x <= "~" else "\\u%04x" % ord(x)) for x in ps)
					out.append(s + ("\\n" if ps.endswith(" ") else ""))
				elif c in "bt":
					if c == "t":
						if not st["t"]:
							continue
						st["t"] = False
					k = labels.get(f[1], len(flat))
			if not nflag and not deleted:
				out.append(st["ps"])
			flush()
	except Quit:
		pass
	return "".join(x + "\n" for x in out).encode()


def case(r):
	labels = r.choice([[], [], ["L1"]])
	l = cmds(r, r.randint(1, 5), 0, labels)
	for lab in labels:
		l.insert(r.randint(0, len(l)), (": " + lab, ([], False, (":", lab))))
	if not l:
		return None
	nflag, gflag = r.random() < .3, r.random() < .1
	nf = r.choice([0, 1, 1, 2, 3])
	names = ["f%d" % i for i in range(nf)] or ["in"]
	files = {n: joinlines(r, ["".join(r.choice("abc é"[:4 if r.random() < .9 else 5]) for _ in range(r.randint(0, 6)))
		for _ in range(r.randint(0, 5))], .1) for n in names}
	script = "\n".join(s for s, _ in l)
	prog = [p for _, p in l]

	def model(f):
		return run(prog, sum((splitlines(f[n]) for n in names), []), nflag, gflag), True
	try:
		return Case("sed %s%s%s %s" % ("-n " if nflag else "", "-g " if gflag else "", q(script),
			" ".join(names if nf else [])), files, remake=model)
	except Skip:
		return None
