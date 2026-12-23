#
# plumb.py -- plumber(8): messages sent through random rules by plumb(1),
# against a model of plumbing(6).
#

import posixpath
import re

from common import Case, kind, mutate, q, word

FIELDS = ("src", "dst", "dir", "kind", "attr", "data")

# pieces of an expression whose match can be only one way: no two that
# follow one another take the same characters
PIECES = ("[a-c]+", "([a-c]+)", "(d?)", "(d)?", "x*", "(y+)", "[0-9]+", "([0-9]+)?", "(:([0-9]+))?", "\\.", "(\\.m)", "/", "é", "(é+)")
TAIL = "(e)(f)(g)(h)(i)(j)(k)(l)(m)(n)(o)?"	# more than $0 to $9


def rword(r, s):
	"""s as a word of a rules file"""
	if s and not re.search(r"[\s'#]", s) and r.random() < .5:
		return s
	return "'" + s.replace("'", "''") + "'"


def pat(r):
	p = []
	for _ in range(r.randint(1, 4)):
		x = r.choice(PIECES)
		if x.strip("()?") not in [y.strip("()?") for y in p]:
			p.append(x)
	if r.random() < .05:
		p.append(TAIL)
	return "".join(p)


def text(r):
	if r.random() < .5:
		return r.choice(["a", "b.m", "ab", "abc", "d/a", "d", "d/a.m", "./d", "d//a", "d/../a", "../nothing", "a:12", "d/a.m:3"])
	return "".join(r.choice(["a", "b", "c", "d", "x", "yy", "1", "20", ".", ".m", "/", ":", "é", "efghijklmn", "efghijklmno", " ", "'", "$0", "🚀"]) for _ in range(r.randint(1, 7)))


class Msg:
	pass


def macro(m, s):
	def sub(k):
		k = k.group(1)
		if k == "$":
			return "$"
		if k.isdigit():
			return m.n[int(k)]
		return m.v[k]
	return re.sub(r"\$(\$|[0-9]|src|dst|dir|attr|data|file|kind)", sub, s)


def clean(s):
	s = posixpath.normpath(s)
	return "/" + s.lstrip("/") if s.startswith("/") else s


def match(m, rule, files):
	"""the message after a rule's patterns, or None"""
	at = None
	for f, p, a in rule:
		t = m.d["data" if f == "data" else f]
		if p == "is":
			ok = t == a
		elif p == "matches":
			click = f == "data" and m.click is not None
			if not click:
				k = re.fullmatch(a, t)
			else:
				k = None
				for i in range(max(0, m.click - 2048), min(m.click + 1, len(t))):
					k = re.compile(a).search(t, i)
					if k and k.end() >= m.click:
						break
					k = None
				if k and at is not None:
					if k.span() != at:
						return None
					continue
			ok = k is not None
			if ok:
				at = k.span()
				g = [k.group(0) or ""] + [x or "" for x in k.groups()]
				m.n = (g + [""] * 10)[:10]
		elif p in ("isfile", "isdir"):
			n = macro(m, a)
			if not n:
				return None
			if m.d["dir"] and n[0] != "/":
				n = m.d["dir"] + "/" + n
			n = clean(n)
			ok = files.get(n) == p
			if ok:
				m.v["file" if p == "isfile" else "dir"] = n
		else:
			m.d[f] = macro(m, a)
			if f != "dir":
				m.v[f] = m.d[f]
			if f == "data":
				m.d["kind"] = m.v["kind"] = "text"
			ok = True
		if not ok:
			return None
	return m


def newmsg(d, click):
	m = Msg()
	m.d = dict(d)
	if d["kind"] != "text":
		m.d["data"] = ""
	m.v = {"file": "", "dir": "", **{f: m.d[f] for f in FIELDS if f != "dir"}}
	m.n = [""] * 10
	m.click = click
	return m


@kind
def plumb(r):
	"""messages plumbed through random rules, each of which starts echo with
	what the message became; then the rules read back, written again and
	the messages sent again"""
	files = {"d/a": b"", "d/a.m": b"", "a": b"", "ab": b"", "b.m": b"", "e/": None}
	fs = {n.rstrip("/"): "isdir" if b is None else "isfile" for n, b in files.items()}
	fs.update({"d": "isdir", ".": "isdir"})
	args = ["$src", "<$0>", "$1", "$2.$3", "$9", "$file", "$dir", "$data", "$attr", "$kind", "$dst", "$$", "$", "$zz", "a b", "#", "", "'"]

	def rules(tag):
		rs, txt = [], ""
		for i in range(r.randint(1, 6)):
			p = []
			for _ in range(r.randint(0, 4)):
				f, v = r.choice([("data", "matches")] * 5 + [("data", "isfile"), ("data", "isdir"), ("data", "isfile"), ("data", "set"), ("attr", "set"),
					("src", "is"), ("kind", "is"), ("kind", "is"), ("dir", "is"), ("attr", "matches"), ("dir", "set"), ("src", "set")])
				a = {"matches": pat(r), "is": r.choice(["text", "text", "img", ".", "d", "it's", "#x"]),
					"isfile": r.choice(["$0", "$1", "$0", "a", "d/$0", "$data"]), "isdir": r.choice(["$0", "$1", "."]), "set": r.choice(["$file", "$0", "z=$1", "é $src", "$$", "d"])}[v]
				if f == "attr" and v == "matches":
					a = r.choice([".*", "(k)=(.*)"])
				p.append((f, v, a))
			act = r.sample(args, r.randint(0, 5))
			port = "%s%d" % (tag, r.randint(0, 4))
			rs.append((p, port, act))
			if r.random() < .2:
				txt += "# a comment\n\n"
			for f, v, a in p:
				txt += "%s%s%s %s%s\n" % (f, r.choice([" ", "\t", "  "]), v, rword(r, a), r.choice(["", "", " # why"]))
			txt += "plumb alwaysstart %s\nplumb start /dis/echo.dis %s\n" % (port, " ".join(rword(r, x) for x in ["%s%d" % (tag, i)] + act))
			txt += "\n" * r.choice([1, 1, 2, 3])
		if r.random() < .3:
			txt = txt.rstrip("\n")
		return rs, txt
	rs, txt = rules("p")
	files["rules"] = txt.encode()
	rs2, txt = rules("n")
	files["rules2"] = txt.encode()
	want, line = [], ["load std", "bind -bc '#spl'^${pid} /chan", "plumber rules"]

	def send(rs, n):
		for i in range(n):
			d = {"src": "%s%d" % (r.choice(["m", "it's", "é "]), i), "dst": "", "dir": r.choice([".", ".", "d", ""]), "kind": r.choice(["text"] * 6 + ["img"]), "attr": "", "data": text(r)}
			c, click = "plumb -s %s -w %s" % (q(d["src"]), q(d["dir"])), None
			if d["kind"] != "text":
				c += " -t " + d["kind"]
			if r.random() < .3:
				click = r.randint(0, len(d["data"]) + 1)
				d["attr"] = "click=%d" % click
				c += " -a click %d" % click
			if r.random() < .3:
				v = word(r, 4, .1, 0)
				d["attr"] += ("\t" if d["attr"] else "") + "k=" + v
				c += " -a k " + q(v)
			w = None
			for p, port, act in rs:
				m = match(newmsg(d, click), p, fs)
				if m:
					m.v["dst"] = port
					w = " ".join([port[0] + str(rs.index((p, port, act)))] + [macro(m, x) for x in act])
					break
			msgs.append((c + " -- " + q(d["data"]) + " >[2] /dev/null; echo ''^$status", w))
	msgs = []
	send(rs, r.randint(1, 6))
	first = list(msgs)
	msgs = []
	send(rs2, r.randint(1, 4))
	for ms, pre in (first, []), (first, ["cat /chan/plumb.rules > r1", "cat r1 > /chan/plumb.rules; echo L^$status", "cat /chan/plumb.rules > r2"]), (msgs, ["cat rules2 > /chan/plumb.rules; echo L^$status"]):
		line += pre
		want += ["L"] if pre else []
		for c, w in ms:
			line.append(c)
			want += [""] if w is not None else ["error"]
			want += [w] if w is not None else []
	line.append("sleep 1")

	def check(res):
		o = sorted(x for x in res.out.decode("utf-8", "replace").split("\n")[:-1] if not x.startswith("plumb: "))	# its log
		if o != sorted(want):
			return "missing %r, not wanted %r" % ([x for x in want if x not in o][:4], [x for x in o if x not in want][:4])
		if res.files.get("r1") != res.files.get("r2"):
			return "the rules read back, written and read again are not the same"
	return Case("; ".join(line), files, check=check)
