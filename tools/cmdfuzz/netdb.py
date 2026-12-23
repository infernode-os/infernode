#
# netdb.py -- ndb/query, ndb/ipquery and what the other query commands
# ask, against models of ndb(6) and RFC 1035 and 3596.
#

import ipaddress

from common import Case, kind, q

ATTRS = ["sys", "dom", "ip", "x", "tcp"]


def lit(v):
	return q(v) if v else "''"


def show(v):
	"""as %q prints it"""
	if v and not any(c in " \t\n'" for c in v):
		return v
	return "'" + v.replace("'", "''") + "'"


@kind
def ndbquery(r):
	"""entries of a database found by a pair, and an attribute of them"""
	vals = [r.choice(["a", "b", "c", "10.0.0.1", "a b", "it's", "#x", "a=b"]) for _ in range(5)]
	db, text = [], ""
	for _ in range(r.randint(1, 12)):
		lines = []
		for i in range(r.randint(1, 4)):
			p = [(r.choice(ATTRS), r.choice(vals)) for _ in range(r.randint(1, 4))]
			lines.append(p)
			text += ("\t" if i else "") + " ".join(a + "=" + q(v) for a, v in p) + r.choice(["", "", "  # x=y"]) + "\n"
			if r.random() < .1:
				text += "# comment\n"
		db.append(lines)
	if r.random() < .1:
		text = text[:-1]
	a, v = r.choice(ATTRS), r.choice(vals)
	hits = [e for e in db if any((a, v) in l for l in e)]
	all_ = r.random() < .5
	if not all_:
		hits = hits[:1]
	out = "".join(" ".join("%s=%s" % (x, show(y)) for l in e for x, y in l) + "\n" for e in hits)
	return Case("ndb/query %s -f db %s %s" % ("-a" if all_ else "", a, q(v)), {"db": text.encode()}, want=out.encode())


@kind
def dnsquery(r):
	"""the question an address or a name is made into: the file asked gives it back"""
	k = r.randrange(4)
	if k == 0:
		a = ipaddress.IPv4Address(r.getrandbits(32))
		s, w = str(a), a.reverse_pointer + " ptr"
	elif k == 1:
		a = ipaddress.IPv6Address(r.getrandbits(128) & r.choice([(1 << 128) - 1, 0xffff, 0xffff << 112 | 0xff, ~0 << 64 & (1 << 128) - 1]))
		s, w = r.choice([str(a), a.exploded]), a.reverse_pointer + " ptr"
		if a.ipv4_mapped or int(a) < 1 << 32:
			return dnsquery(r)
	elif k == 2:
		s = r.choice(["example.com", "x-y.be", "host", "z.de"])
		w = s + " ip"
	else:
		s = w = r.choice(["example.com mx", "1.0.0.127.in-addr.arpa ptr", "b.a.ip6.arpa ptr"])
	if r.random() < .5 and k < 2:
		s += " ptr"
	n = "" if r.random() < .5 else "\n"
	if r.random() < .5:
		return Case("echo -n > srv; ndb/dnsquery -s srv %s" % q(s), {}, want=(w + "\n").encode())
	return Case("echo -n > srv; ndb/dnsquery -s srv", {"in": (s + n).encode()}, want=("> " + w + "\n> ").encode())
