#
# files.py -- the programs that make, move, copy and remove files: what a run
# of them leaves is the tree a model has, and each says when it fails.
#

import copy

from common import Case, data, kind, q

NAMES = ["a", "b", "c", "a b", "é", "x.y", "-n", "it's"]


def tree(r, depth=0):
	return {n: tree(r, depth + 1) if depth < 3 and r.random() < .45 else data(r, 60)[:9000] for n in r.sample(NAMES, r.randint(0, 4))}


def flat(t, p=""):
	o = {}
	for n, v in t.items():
		o[p + n] = None if isinstance(v, dict) else v
		if isinstance(v, dict):
			o.update(flat(v, p + n + "/"))
	return o


def at(t, p):
	"""what is at a path: a dict, bytes, or None"""
	for n in p.split("/"):
		if n in ("", "."):
			continue
		if not isinstance(t, dict) or n not in t:
			return None
		t = t[n]
	return t


def split(p):
	d, _, n = p.rstrip("/").rpartition("/")
	return d, n


def path(r, t, new=.2):
	"""a name in the tree, or beside one that is"""
	ps = list(flat(t)) or ["a"]
	p = r.choice(ps)
	if r.random() < new:
		d = split(p)[0]
		p = (d + "/" if d else "") + r.choice(NAMES)
	return p


def norm(p):
	return "/".join(x for x in p.split("/") if x not in ("", "."))


def spell(r, t, p):
	"""the same name, now and then written otherwise"""
	if r.random() < .1:
		p = p.replace("/", "//", 1)
	if r.random() < .1 or p[0] == "-":
		p = "./" + p
	if isinstance(at(t, p), dict) and r.random() < .15:
		p += "/"
	return q(p)


def differ(res, want, under="t/"):
	got = {n[len(under):]: b for n, b in res.files.items() if n.startswith(under)}
	got.update({n[len(under):]: None for n in res.files.dirs if n.startswith(under)})
	want = flat(want)
	if got == want:
		return None
	return "missing %r, not there %r, wrong %r" % (sorted(set(want) - set(got))[:3], sorted(set(got) - set(want))[:3], [n for n in want if n in got and got[n] != want[n]][:3])


def fileops(r, op):
	"""a run of an operation: op(tree) does one to the model and gives the
	command and whether it is to succeed"""
	t = tree(r)
	files = {"t/": None}
	for n, b in flat(t).items():
		files["t/" + n + ("/" if b is None else "")] = b
	s, want = ["load std"], []
	mem = r.random() < .3		# in a file system of Inferno's own
	if mem:
		s += ["mkdir m", "memfs m", "fs write m t >[2] /dev/null", "cd m"]
	else:
		s.append("cd t")
	for _ in range(r.randint(1, 6)):
		c, ok = op(r, t)
		s.append("if {%s} {echo yes} {echo no}" % c)
		want.append("yes" if ok else "no")
	if mem:
		s += ["cd ..", "rm -r t", "mkdir t", "fs write t m >[2] /dev/null", "unmount m"]

	def check(res):
		return differ(res, t)
	return Case("\n".join(s), files, want=("\n".join(want) + "\n").encode(), check=check)


def mvto(t, src, dst):
	"""one file or directory to the name dst"""
	v = at(t, src)
	if v is None:
		return False
	(sd, sn), (dd, dn) = split(norm(src)), split(norm(dst))
	d = at(t, dd)
	if not isinstance(d, dict) or (sd, sn) == (dd, dn):
		return False
	old = d.get(dn)
	if isinstance(v, dict) and (sd != dd or old is not None):
		return False		# only renamed, and not over another
	if isinstance(old, dict) and (sd != dd or old):
		return False
	del at(t, sd)[sn]
	d[dn] = v
	return True


@kind
def mv(r):
	"""mv(1): the files are where the model has them, and nothing is lost"""
	def op(r, t):
		n = r.choice([1, 1, 1, 2, 3])
		src = [path(r, t) for _ in range(n)]
		dst = path(r, t, .6)
		c = "mv %s %s" % (" ".join(spell(r, t, p) for p in src), spell(r, t, dst))
		to = at(t, dst)
		if n == 1 and (not isinstance(to, dict) or isinstance(at(t, src[0]), dict)):
			return c, mvto(t, src[0], dst)
		if not isinstance(to, dict):
			return c, False
		return c, all([mvto(t, p, dst + "/" + split(p)[1]) for p in src])
	return fileops(r, op)


@kind
def rm(r):
	"""rm(1): what is named goes, and nothing else"""
	def op(r, t):
		fl = r.choice(["", "", "-r ", "-r ", "-f ", "-rf ", "-rF "])
		ok, ps = True, [path(r, t) for _ in range(r.choice([1, 1, 2, 3]))]
		c = "rm %s%s" % (fl, " ".join(spell(r, t, p) for p in ps))
		for p in ps:
			v = at(t, p)
			if v is None or isinstance(v, dict) and v and "r" not in fl:
				ok = ok and "f" in fl
				continue
			del at(t, split(p)[0])[split(p)[1]]
		return c, ok
	return fileops(r, op)


def cpto(t, src, dst, rec):
	"""one file, or with rec one directory, to the name dst"""
	v, (dd, dn) = at(t, src), split(norm(dst))
	d = at(t, dd)
	if v is None or not isinstance(d, dict):
		return False
	if isinstance(v, dict):
		if not rec or dn in d:
			return False
		# into itself: all but the copy, and it is said
		inside = (norm(dst) + "/").startswith(norm(src) + "/")
		d[dn] = copy.deepcopy(v)
		return not inside
	if isinstance(d.get(dn), dict) or norm(src) == norm(dst):
		return False
	d[dn] = v
	return True


def cps(r, cmd):
	def op(r, t):
		n, rec = r.choice([1, 1, 1, 2, 3]), r.random() < .6
		src = [path(r, t) for _ in range(n)]
		dst = path(r, t, .5)
		c = cmd + " %s%s %s" % ("-r " if rec else "", " ".join(spell(r, t, p) for p in src), spell(r, t, dst))
		to = at(t, dst)
		if not isinstance(to, dict):
			if n > 1 or rec and (to is not None or not isinstance(at(t, src[0]), dict)):
				return c, False
			return c, cpto(t, src[0], dst, rec)
		return c, all([norm(p) != norm(dst) and cpto(t, p, dst + "/" + split(p)[1], rec) for p in src])
	return fileops(r, op)


@kind
def cp(r):
	"""cp(1): what was there stays, and the copy is all of it"""
	return cps(r, "cp")


@kind
def fcp(r):
	"""fcp, cp by several readers and writers: the same"""
	return cps(r, r.choice(["fcp", "fcp", "fcp -R 1", "fcp -W 1", "fcp -R 1 -W 1", "fcp -R 3 -W 2"]))


def sized(t, p, out, bs):
	"""du's lines for a directory, and its size"""
	n = 0
	for k in sorted(t):
		if isinstance(t[k], dict):
			m = sized(t[k], p + k + "/", out, bs)
			out.append((m, p + k))
			n += m
		else:
			n += len(t[k])
	return n


@kind
def du(r):
	"""du(1): each directory, and the total, in kilobytes rounded up"""
	t = tree(r)
	files = {"t/": None}
	for n, b in flat(t).items():
		files["t/" + n + ("/" if b is None else "")] = b
	bs = r.choice([None, 1, 512, 1000, 1024, 4096])
	kb = lambda n: ((n + (bs or 1024) - 1) // (bs or 1024) * (bs or 1024) + 1023) // 1024
	opt = " -b %s" % r.choice([str(bs)] + (["%dk" % (bs // 1024)] if bs % 1024 == 0 else [])) if bs else ""
	s, want, ok = [], [], True
	for p in r.sample(["t"] + ["t/" + n for n in flat(t)] + ["nothere"], r.randint(1, 2)):
		s.append(q(p))
		v = {"t": t}
		v = at(v, p)
		if v is None:
			ok = False
		elif isinstance(v, dict):
			out = []
			n = sized(v, p + "/", out, bs)
			want += out + [(n, p)]
		else:
			want.append((len(v), p))
	want = ["%-4d %s\n" % (kb(n), q2(p)) for n, p in want] + ["yes\n" if ok else "no\n"]
	return Case("load std\nif {du%s %s} {echo yes} {echo no}" % (opt, " ".join(s)), files, want="".join(want).encode())


def q2(s):
	"""%q"""
	return "'" + s.replace("'", "''") + "'" if any(c in " '" for c in s) else s


@kind
def mkdir(r):
	"""mkdir(1): with and without -p"""
	def op(r, t):
		ps, pf = [], r.random() < .6
		for _ in range(r.choice([1, 1, 2])):
			p = path(r, t, .5)
			ps.append(p + "/" + r.choice(NAMES) if r.random() < .4 else p)
		ok = True
		for p in ps:
			if not pf:
				d, n = split(p)
				d = at(t, d)
				if isinstance(d, dict) and n not in d:
					d[n] = {}
				else:
					ok = False
				continue
			d = t
			for n in p.split("/"):
				d = d.setdefault(n, {})
				if not isinstance(d, dict):
					ok = False
					break
		return "mkdir %s%s" % ("-p " if pf else "", " ".join(spell(r, t, p) for p in ps)), ok
	return fileops(r, op)


@kind
def chmod(r):
	"""chmod(1): the mode ls gives after it"""
	m = 0o644
	s, want = ["load std", "chmod 644 f"], []
	for _ in range(r.randint(1, 5)):
		bad = r.random() < .15
		if bad:
			c = r.choice(["1000", "8", "77777777777777777777777", "u", "u*r", "+q", "7x", "9", "''", "64 4"])
			c = c if c[0] == "'" else q(c)
		elif r.random() < .4:
			m = r.randint(0, 0o7) << 6 | r.randint(0, 0o77) | 0o600
			c = r.choice(["%o", "8r%o", "0%o"]) % m
		else:
			who, o = "".join(r.sample("ugoa", r.randint(0, 3))), r.choice("+-=")
			perm = "".join(r.sample("rwx", r.randint(0, 3)))
			w = sum({"u": 0o700, "g": 0o70, "o": 7}.get(x, 0) for x in who)
			if "a" in who or not who:
				w = 0o777
			b = sum({"r": 0o444, "w": 0o222, "x": 0o111}[x] for x in perm) & w
			m = m | b if o == "+" else m & ~b if o == "-" else m & ~w | b
			c = who + o + perm
			c = q(c) if "=" in c else c
		gone = r.random() < .15
		s.append("if {chmod %s %sf} {echo yes} {echo no}" % (c, "nothere " if gone else ""))
		want.append("no" if bad or gone else "yes")
		s.append("{ls -l f | sed 's/ .*//'}")
		want.append("--" + "".join("".join(x if m >> (3 * i) & v else "-" for x, v in (("r", 4), ("w", 2), ("x", 1))) for i in (2, 1, 0)))
	return Case("\n".join(s), {"f": b"x"}, want=("\n".join(want) + "\n").encode())


@kind
def touch(r):
	"""touch(1): made if it is not there, unless -c; the time given; what is in it kept"""
	here, c, bad = r.random() < .5, r.random() < .3, r.random() < .2
	t = r.choice(["abc", "''", "1x", "-5", "99999999999", "99999999999999999999999"]) if bad else r.choice([1, 86400, 2147483647, r.randint(1, 2**31 - 1)])
	l = "load std\nif {touch %s-t %s f} {echo yes} {echo no}\nif {ftest -e f} {du -nt f}" % ("-c " if c else "", t)
	ok = not bad and (here or not c)
	b = data(r, 20)
	want = "yes\nf %d %d 0\n" % (t, len(b) if here else 0) if ok else "no\n"

	def check(res):
		got = res.files.get("f")
		if got != (b if here else b"" if ok else None):
			return "the file is %r" % got
	if not ok:
		l = l[:l.rindex("\n")]
	return Case(l, {"f": b} if here else {}, want=want.encode(), check=check)
