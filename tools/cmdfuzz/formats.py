#
# formats.py -- filters and formats the other files leave out: tsort(1),
# uuencode(1), man2html and man2txt (man(1)), and the dbm(2) commands.
#

import binascii
import re

from common import Case, data, kind, mutate, q, splitlines, text, word
from docs import mantext


@kind
def tsort(r):
	"""every label once, each after what the input puts before it"""
	names = list(dict.fromkeys(re.sub(r"\s", "_", word(r, 4)) for _ in range(r.randint(1, 12))))
	order = {}
	lines = []
	loop = r.random() < .2
	for _ in range(r.randint(0, 20)):
		i = [r.randrange(len(names)) for _ in range(r.choice([1, 2, 2, 2, 3, 5]))]
		if not loop:
			i = [i[0]] + [j for j in i[1:] if j >= i[0]]
		w = [names[j] for j in i]
		for x in w:
			order.setdefault(x, set())
		order[w[0]] |= set(w[1:]) - {w[0]}
		lines.append(r.choice(["", " ", "\t"]) + r.choice([" ", "\t", "  "]).join(w))
	if r.random() < .05:	# a chain as deep as a real one can be
		n = r.choice([1000, 5000])
		loop, order = False, {str(i): {str(i + 1)} for i in range(n)}
		order[str(n)] = set()
		lines = ["%d %d" % (i, i + 1) for i in range(n)]
	b = ("\n".join(lines) + r.choice(["\n", ""])).encode()

	def check(x):
		o = splitlines(x.out)
		if sorted(o) != sorted(order):
			return "the labels are not each there once"
		at = {n: i for i, n in enumerate(o)}
		if not loop:
			for a in order:
				for c in order[a]:
					if at[a] > at[c]:
						return "%s is after %s" % (a, c)
	return Case("tsort", {"in": b}, ok=True, check=check)


@kind
def uuenc(r):
	"""what uuencode writes is what Python's decoder reads"""
	b = data(r)

	def check(x):
		l = x.out.split(b"\n")
		if not re.fullmatch(rb"begin [0-7]+ a name", l[0]) or l[-2:] != [b"end", b""]:
			return "no begin or end"
		o = b"".join(binascii.a2b_uu(i + b"\n") for i in l[1:-3])
		return None if o == b else "decoded, it is not the file"
	return Case(r.choice(["uuencode 'a name'", "uuencode in 'a name'", "cat in | uuencode 'a name'"]), {"in": b}, ok=True, check=check)


@kind
def manconv(r):
	"""manual pages, whole and damaged, made HTML and text"""
	b = mantext(r)
	if r.random() < .3:
		b = mutate(r, b)
	return Case(r.choice(["man2html in 2", "man2html in", "man2txt in", "man2txt -p %d in" % r.choice([0, 1, 5, 40, 10000])]), {"in": b}, ok=True)


# strings of nibbles that bring dbm(2)'s hash back to the state it began in:
# in any order they have one hash
HITAB = (61, 57, 53, 49, 45, 41, 37, 33, 29, 25, 21, 17, 13, 9, 5, 1)


def samehash(r, n):
	loops = []
	while len(loops) < 6:
		s = bytes(r.choice(b"abcdefghijklmnopqrstuvwxyz") for _ in range(4))
		if sum(HITAB[c & 15] + HITAB[c >> 4] for c in s) % 64 == 0 and s not in loops:
			loops.append(s)
	o = set()
	while len(o) < n:
		k = loops[:]
		r.shuffle(k)
		o.add(b"".join(k).decode())
	return sorted(o)


@kind
def dbm(r):
	"""a dbm(2) database, through dbm/store, delete, fetch and list, against a dict"""
	d, offered = {}, set()
	cmds = [">db.pag; >db.dir"]
	fs = {}
	same = r.random() < .1
	keys = samehash(r, 200) if same else [re.sub(r"\s", "_", word(r, 8)) for _ in range(r.choice([3, 30, 300]))]
	keys = [k for k in dict.fromkeys(keys) if not k.startswith("-")]
	for n in range(r.randint(1, 5)):
		if r.random() < .6:
			ls = []
			for _ in range(r.choice([1, 10, 200])):
				k, v = r.choice(keys), r.choice(["", "v", "x" * r.randint(1, 60), "é y", "z" * r.choice([400, 480, 520, 2000])])
				ls.append(k + r.choice(" \t") + v + "\n")
				offered.add((k, v))
				if k not in d and (len(k.encode()) + len(v.encode()) + 6 < 512):
					d[k] = v
			fs["s%d" % n] = "".join(ls).encode()[:r.choice([None, -1])]
			cmds.append("dbm/store db < s%d >[2] /dev/null" % n)
		else:
			k = r.choice(keys)
			d.pop(k, None)
			cmds.append("dbm/delete db %s >[2] /dev/null" % q(k))
	cmds.append("dbm/list db")

	def check(x):
		got = {}
		for l in splitlines(x.out):
			k, _, v = l.partition("\t")
			if k in got:
				return "%s is there twice" % k
			got[k] = v
		if same:	# a full block refuses some, and which is not known
			return None if set(got.items()) <= offered and (got or not d) else "not what was stored"
		if got != d:
			return "lost %s, not stored %s" % ([k for k in d if d[k] != got.get(k)][:3], [k for k in got if got[k] != d.get(k)][:3])
	return Case("; ".join(cmds), fs, check=check)


@kind
def dbmbad(r):
	"""a damaged database is an error, not a crash or a loop"""
	pag = bytearray(1024 * r.randint(0, 3))
	for p in range(0, len(pag), 512):
		at, n = 512, 0
		for i in range(r.randint(0, 6) * 2):
			s = word(r, 6).encode()
			at -= len(s)
			pag[p + at:p + at + len(s)] = s
			n += 1
			pag[p + 2 * n:p + 2 * n + 2] = at.to_bytes(2, "big")
		pag[p:p + 2] = n.to_bytes(2, "big")
	d = bytes(r.choice([0, 0, 1, 3, 7, 255]) for _ in range(r.choice([0, 1, 100, 8192, 9000])))
	return Case("dbm/%s" % r.choice(["list db", "keys db", "fetch db a", "delete db a", "store db a b", "store db"]),
		{"db.pag": mutate(r, bytes(pag)), "db.dir": d, "in": text(r)})
