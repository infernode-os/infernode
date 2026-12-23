#
# shmods.py -- sh's modules arg and mload, and the small file servers
# ramfile and pipefs.
#

from common import ALPHA, Case, kind, q, word

TRY = "fn try { rescue '*' {echo none} $* }; "


@kind
def shmload(r):
	"""mload and munload: which module answers for a command in which name space, sh-mload(1)"""
	probes = {
		"if": ("std", "%s if {~ 1 1} {echo yes}", {"std": "yes"}),
		"splitl": ("string", "try {echo ${%s splitl abc b}}", {"string": "a bc"}),
		"expr": ("", "try {echo ${%s expr 9223372036854775807 1 +}}", {"expr": "-9223372036854775808", "mpexpr": "9223372036854775808"}),
	}
	ns, l, want = {}, [], []
	for _ in range(r.randint(2, 14)):
		n, k = r.choice("abc"), r.random()
		if k < .35:
			ms = [r.choice(["std", "string", "expr", "mpexpr"]) for _ in range(r.randint(1, 3))]
			l.append("mload %s %s" % (n, " ".join(ms)))
			for m in ms:
				if m not in ns.setdefault(n, []):
					ns[n].insert(0, m)
		elif k < .6:
			m = r.choice(["std", "string", "expr", "mpexpr"])
			l.append("munload %s %s; echo st $status" % (n, m))
			if m in ns.get(n, []):
				ns[n].remove(m)
				want.append("st ")
			else:
				want.append("st fail")
		else:
			p = r.choice(sorted(probes))
			_, cmd, by = probes[p]
			v = [by[m] for m in ns.get(n, []) if m in by]
			if not v and p == "if":
				continue	# sh looks for a file of the name space's name
			l.append(cmd % n)
			want.append(v[0] if v else "none")
	return Case("load std mload; " + TRY + "; ".join(l), want="".join(w + "\n" for w in want).encode())


@kind
def sharg(r):
	"""arg: options, their arguments and what is left, sh-arg(1)"""
	specs = []
	for _ in range(r.randint(0, 4)):
		specs.append(("".join(r.choice("abcdé") for _ in range(r.randint(1, 3))), r.choice([0, 0, 0, 1, 1, 2])))
	if r.random() < .2:
		specs.append(("*", 0))
	args = []
	for _ in range(r.randint(0, 6)):
		k = r.random()
		if k < .6:
			args.append("-" + "".join(r.choice("aabbccddéz") for _ in range(r.randint(1, 4))))
		elif k < .7:
			args.append(r.choice(["--", "-", "", "---"]))
		else:
			args.append(word(r, 4))
	want, rest, cur, bad = [], list(args), "", False
	while True:
		if not cur:
			if not rest or len(rest[0]) < 2 or rest[0][0] != "-":
				break
			cur = rest.pop(0)[1:]
			if cur == "-":
				cur = ""
				break
		o, cur = cur[0], cur[1:]
		for s, n in specs:
			if o in s or s == "*":
				break
		else:
			bad = True
			break
		got = []
		for _ in range(n):
			if cur:
				got.append(cur)
				cur = ""
			elif rest:
				got.append(rest.pop(0))
			else:
				bad = True
		if bad:
			break
		want.append("opt %s %d%s" % (o, len(got), "".join(" [" + g + "]" for g in got)))
	if not bad:
		want.append("rest %d%s" % (len(rest), "".join(" [" + g + "]" for g in rest)))
	show = "{echo opt $opt $#arg '['^$arg^']'} "
	zero = "{echo opt $opt 0} "
	cmd = "load std arg; * = (" + " ".join(q(a) for a in args) + "); arg "
	cmd += "".join(q(s + "+" * n) + " " + (show if n else zero) for s, n in specs)
	cmd += "- $*; if {~ $#* 0} {echo rest 0} {echo rest $#* '['^$*^']'}"
	return Case(cmd, want="".join(w + "\n" for w in want).encode(), ok=not bad)


@kind
def ramfile(r):
	"""a file in ramfile(4)'s memory, written and read at offsets"""
	data = word(r, 20) if r.random() < .5 else ""
	l = ["ramfile f %s" % q(data) if data else "ramfile f"]
	data, want, files = data.encode(), b"", {}
	for i in range(r.randint(1, 6)):
		if r.random() < .6:
			d = "".join(r.choice(ALPHA) for _ in range(r.randint(1, 30))).encode()
			rec = r.choice([0, 0, 1, 2, r.randint(0, 100), 2147483647, 1 << 32])
			files["d%d" % i] = d
			l.append("dd -if d%d -of f -bs %d -oseek %d" % (i, len(d), rec))
			off = rec * len(d)
			if off + len(d) > 64 << 20:
				continue	# refused
			if off == 0:
				data = b""	# as an editor writes a file
			data = data.ljust(off, b"\0")
			data = data[:off] + d + data[off + len(d):]
		l.append("cat f")
		want += data
	return Case("; ".join(l), files, want=want)


@kind
def pipefs(r):
	"""files read and written through commands, pipefs(4)"""
	files = {"d/" + n: "".join(r.choice(ALPHA + "\n ") for _ in range(r.choice([0, 5, 300, 9000, 70000]))).encode() for n in "ab"}
	want = b""
	l = ["mkdir m", "pipefs -c -r 'tr a-c A-C' -w 'tr x-z X-Z' d m"]
	up = lambda b: b.translate(bytes.maketrans(b"abc", b"ABC"))
	down = lambda b: b.translate(bytes.maketrans(b"xyz", b"XYZ"))
	now = {n[2:]: b for n, b in files.items()}
	for i in range(r.randint(1, 5)):
		n, k = r.choice(sorted(now)), r.random()
		if k < .5:
			l.append("cat m/" + n)
			want += up(now[n])
		elif k < .7:
			o = r.randint(0, len(now[n]) + 2)
			l.append("read -o %d 50 < m/%s" % (o, n))
			want += up(now[n])[o:o + 50]
		else:
			to = r.choice(["a", "b", "c", "e"])
			if to == n:
				continue
			# sh goes on before the last close of a file it ran a command to write
			l.append("cp d/%s m/%s; sleep 1; cat d/%s" % (n, to, to))
			now[to] = down(now[n])
			want += now[to]
	return Case("; ".join(l), files, want=want)


@kind
def styxchat(r):
	"""9P messages written as text, styxchat(8), and read back as styx(2) prints them"""
	l, want, tag = [], [], 1

	def num(bits, unsigned):
		v = r.choice([0, 1, 7, r.getrandbits(bits), (1 << bits) - 1, 1 << bits - 1, -1, -(1 << bits - 1)])
		if bits == 64 and v >> 63 == 1:
			v = -1
		a = abs(v)
		s = ("-" if v < 0 else "") + r.choice(["%d" % a, "16r%x" % a, "8r%o" % a])
		if v == -1 and r.random() < .5:
			s = "~0"
		v &= (1 << bits) - 1
		if not unsigned and v >> bits - 1:
			v -= 1 << bits
		return s, v

	for _ in range(r.randint(1, 8)):
		if r.random() < .15:
			bad = r.choice(["zz", "12x", "", "16r", "4294967296", "-2147483649", "~1", "99999999999"])
			l.append("Tclunk " + q(bad))
			want.append("?bad number: " + (bad or "''"))
			continue
		(f, fv), k = num(32, True), r.randrange(3)
		if k == 0:
			l.append("Tclunk " + f)
			want.append("-> Tmsg.Clunk(%d,%d)" % (tag, fv))
		elif k == 1:
			(o, ov), (c, cv) = num(64, False), num(32, True)
			l.append("Tread %s %s %s" % (f, o, c))
			want.append("-> Tmsg.Read(%d,%d,%d,%d)" % (tag, fv, ov, cv))
		else:
			ns = [word(r, 4, punct=0) for _ in range(r.randint(0, 3))]
			(g, gv) = num(32, True)
			l.append(" ".join(["Twalk", f, g] + ns))
			want.append("-> Tmsg.Walk(%d,%d,%d,%s)" % (tag, fv, gv, "array[] of {" + ",".join('"%s"' % n for n in ns) + "}" if ns else "nil"))
		tag += 1
	return Case("styxchat /dev/null < in | grep '^[-?]'", {"in": "".join(x + "\n" for x in l).encode()},
		want="".join(w + "\n" for w in want).encode())
