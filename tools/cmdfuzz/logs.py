#
# logs.py -- the tools that keep one tree as another is, by a log of what has
# changed: install/updatelog, applylog and mergelog.
#

import os

from archives import canary, evilname
from common import Case, data, kind, mutate, q, word


def nameok(n, t):
	return not any(o == n or o.startswith(n + "/") or n.startswith(o + "/") for o in t)


def treetoo(r, old=None):
	"""a tree for the tools that install trees: names -> bytes, old changed if
	there is one, and no name of one a directory of the other"""
	t = {}
	for n, v in (old or {}).items():
		k = r.random()
		if k < .5:
			t[n] = v
		elif k < .8:
			t[n] = data(r, 200)
	for _ in range(r.choice([0, 1, 2, 4, 15])):
		n = "/".join(r.choice(["", "", "", " ", "'", "-"]) + word(r, r.choice([1, 2, 8]), .1, 0) for _ in range(r.randint(1, 3)))
		if nameok(n, [*t, *(old or {})]):
			t[n] = data(r, 200)
	return t


@kind
def applylog(r):
	"""a tree logged by install/updatelog, changed and logged again; a client
	that took the first by install/applylog and changed some of it itself takes
	the second, and one that had nothing takes the whole log, and it merged"""
	v1 = treetoo(r)
	v2 = treetoo(r, v1)
	files = {"s/" + n: b for n, b in v1.items()}
	files.update({x: None for x in ("s/", "c/", "c2/", "c3/")})
	files.update({"p": b"+\n", "log": b"", "cl": b"", "cl2": b"", "cl3": b""})
	i = 0

	def put(d, n, b):		# with a time no other has: that is what tells of a change
		nonlocal i
		i += 1
		files["f%d" % i] = b
		return ["mkdir -p " + q(os.path.dirname(d + n)), "cp f%d %s; touch -t %d %s" % (i, q(d + n), 1000 + i, q(d + n))]
	up = "install/updatelog -p p -r s log > d%d; cat d%d >> log"
	line = [up % (1, 1), "install/applylog cl c s < log"]
	dirs = lambda t: {"/".join(n.split("/")[:k]) for n in t for k in range(1, n.count("/") + 1)}
	for n in sorted(set(v1) | set(v2)):
		if n not in v2:
			line.append("rm " + q("s/" + n))
		elif v1.get(n) != v2[n]:
			line += put("s/", n, v2[n])
	line += ["rm " + q("s/" + n) for n in sorted(dirs(v1) - dirs(v2), reverse=True)]
	line.append(up % (2, 2))
	how = r.choice(["", "", "-s ", "-c "])
	want, conflicts = dict(v1), 0
	for n in sorted(set(v1) | set(v2)):
		k, mine = r.random(), v1.get(n)
		if k < .12:
			mine = r.choice([b"mine\n", b"", v2.get(n, b"x")])
			line += put("c/", n, mine)
		elif k < .2 and n in v1:
			mine = None
			line.append("rm " + q("c/" + n))
		new = v2.get(n)
		if new != v1.get(n):
			if mine == v1.get(n) and not (k < .12) or mine == new and n in v1 or how == "-s ":
				mine = new
			else:
				conflicts += 1
		if mine is None:
			want.pop(n, None)
		else:
			want[n] = mine
	line += ["install/applylog %scl c s < log > /dev/null; echo ''^$status" % how,
		"install/applylog cl2 c2 s < log; echo ''^$status",
		"install/mergelog d1 < d2 > m; install/applylog cl3 c3 s < m; echo ''^$status",
		"install/updatelog -p p -r s log | wc -l", "install/applylog cl2 c2 s < log; echo ''^$status"]

	def check(res):
		for d, w in ("c2/", v2), ("c3/", v2), ("c/", want):
			g = {n[len(d):]: v for n, v in res.files.items() if n.startswith(d) and v is not None}
			g.pop("", None)
			if g != w:
				return "%s%s: missing %r, not wanted %r, wrong %r" % (how, d, sorted(set(w) - set(g))[:3], sorted(set(g) - set(w))[:3], [n for n in w if n in g and g[n] != w[n]][:3])
		o = res.out.decode().split("\n")
		if [x.strip() for x in o[1:]] != ["", "", "0", "", ""] or how == "" and (o[0] == "") != (conflicts == 0) or how != "" and o[0] != "":
			return "said %r, with %d conflicts" % (o, conflicts)
	return Case("; ".join(line), files, check=check)


@kind
def logbad(r):
	"""a log from a stranger: applylog, updatelog and mergelog say what is wrong
	and end, and nothing outside the client's tree is changed"""
	def name():
		return r.choice(["a", "a", "a/b", "x", "/a", "", ".", "a/./b", "-", "../canary", "a/../../canary", "/../canary"] + [evilname(r)] * 3)

	def num(l):
		return r.choice(l * 4 + ["-1", "", "x", "2147483648", "4294967296", "18446744073709551616", "0", "1e3"])

	def log():
		b = b""
		for i in range(r.randint(0, 6)):
			f = [num(["5"]), num([str(i)]), r.choice(["a", "a", "a", "c", "d", "d", "m", "z", "", "aa"]), name(), r.choice(["-", "-", "f", name()]),
				num(["644", "20000000755", "0", "777"]), "u", r.choice(["g", "-", ""]), num(["1"]), num(["3"])] + r.choice([[], [], ["0" * 32], ["x"] * 5])
			if r.random() < .08:
				f.pop(r.randrange(len(f)))
			b += " ".join(q(x) for x in f).encode() + b"\n"
		return mutate(r, b) if r.random() < .3 else b
	line = "; ".join(["install/applylog %scl out s < in" % r.choice(["", "", "-s ", "-c ", "-n ", "-e ", "-ug "]),
		"install/updatelog -p p -r out %scl > out/l" % r.choice(["", "", "-s ", "-c ", "-t 5 6 ", "-x a "]), "install/mergelog cl < in > out/m"])
	files = {"in": log(), "cl": log() if r.random() < .3 else b"", "out/": None, "s/f": b"fff", "s/a/b": b"bbb", "p": b"+\n", "canary": b"keep\n"}
	if r.random() < .5:
		files["out/" + r.choice(["a", "x", "a/b"])] = b"mine"

	def check(res):
		res.files.pop("cl", None)
		for n in ("s/f", "s/a/b", "p"):
			if res.files.pop(n, None) != files[n]:
				return n + " was changed"
		for n in ("s/", "s", "s/a", "s/a/"):
			res.files.pop(n, None)
		return canary(res)
	return Case(line, files, check=check)
