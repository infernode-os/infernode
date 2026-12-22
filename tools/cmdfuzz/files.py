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
