#
# daemons.py -- localcron(8) and logfile(4), against models of their pages.
#

import time

from common import Case, kind, word


def times(r, lo, hi, now):
	"""a field, and the set of times it names; now is likely in it"""
	if r.random() < .3:
		return "*", None
	s, t = [], set()
	for _ in range(r.choice([1, 1, 2, 3])):
		a = r.choice([r.randint(lo, hi), now, lo, hi])
		if r.random() < .5:
			b = r.randint(a, hi)
			s.append(r.choice(["%d-%d", "%02d-%d"]) % (a, b))
			t.update(range(a, b + 1))
		else:
			s.append(str(a))
			t.add(a)
	return ",".join(s), t


def bad(r, lo, hi):
	return r.choice(["%d" % (hi + 1), "-", ",", "1,", "1-", "*/2", "1-2-3", "x", "3-2", "99999999999", "1,,2", "%d-%d" % (lo, hi + 1), "-1"] + (["0"] if lo else []))


@kind
def localcron(r):
	"""the jobs of the present minute are run, of the lines that are jobs"""
	# the times are chosen about the time now, which the case then asks for
	n = time.gmtime()
	limits = ((0, 59, n.tm_min), (0, 23, n.tm_hour), (1, 31, n.tm_mday), (1, 12, n.tm_mon), (0, 6, (n.tm_wday + 1) % 7))
	lines, jobs = [], []
	for i in range(r.randint(0, 8)):
		k = r.random()
		if k < .15:
			lines.append(r.choice(["", " ", "# * * * * * local echo no", "\t# x", "* * * * *", "* * * * * local", "* * *", "* * * * * local  "]))
			continue
		f = [times(r, *x) for x in limits]
		good = k < .85
		if not good:
			j = r.randrange(5)
			f[j] = (bad(r, *limits[j][:2]), None)
		host = r.choice(["local"] * 5 + ["other"])
		sep = r.choice([" ", " ", "\t", "  "])
		lines.append(r.choice(["", "", " "]) + sep.join([x[0] for x in f] + [host, "echo j%d  '#' > ../r%d" % (i, i)]))
		if good:
			jobs.append((i, host, [x[1] for x in f]))
	t = "\n".join(lines) + ("\n" if r.random() < .8 else "")
	files = {"t": t.encode(), "w/": None, "w/cron/": None}
	line = "mkdir w/cron/`{cat /dev/user}; cp t w/cron/`{cat /dev/user}^/cron; bind -b w /; cd w; localcron -d >[2] /dev/null; date -n; {localcron >[2] /dev/null &}; sleep 1; date -n"

	def check(res):
		o = res.out.decode().split("\n")
		want = ["user root" if o[0] == "user root" else o[0]] + ["\tjob echo j%d  '#' > ../r%d on host %s" % (i, i, h) for i, h, _ in jobs]
		if o[:-3] != want:
			return "jobs %r, not %r" % (o[:-3], want)
		a, b = int(o[-3]), int(o[-2])
		if a // 60 != b // 60:
			return None		# a minute passed meanwhile: either's jobs
		n = time.gmtime(a)
		at = (n.tm_min, n.tm_hour, n.tm_mday, n.tm_mon, (n.tm_wday + 1) % 7)
		w = {"r%d" % i for i, h, t in jobs if h == "local" and all(x is None or y in x for x, y in zip(t, at))}
		g = {x for x in res.files if x[0] == "r"}
		if w != g:
			return "ran %r, not %r, at %r" % (sorted(g), sorted(w), at)
	return Case(line, files, check=check)


@kind
def logfile(r):
	"""what is written to it is read back, as much of the end as it keeps"""
	size = r.choice([1, 10, 100, 5000, 32768])
	line, want, all = ["load std; logfile -%d l" % size], b"", b""
	files = {}
	for i in range(r.randint(1, 12)):
		if r.random() < .6 or not all:
			b = (word(r, 9) * r.choice([1, 1, 3, 40, 700])).encode()[:r.choice([size, size, 1 << 20, 20])]
			if len(b) > 8192:	# a write each
				b = b[:8192]
			files["f%d" % i] = b
			line.append("cat f%d > l >[2] /dev/null; echo ''^$status" % i)
			want += b"\n" if len(b) <= size else b"write error\n"
			all += b[:size]
		else:
			n = r.choice([1, 7, 100, 9000])
			line.append("read %d < l; echo" % n)
			want += all[-size:][:n] + b"\n"
	return Case("; ".join(line), files, want)
