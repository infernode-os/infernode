#
# common.py -- what tools/cmdfuzz's generators share: random text, quoting for
# sh(1), and a case.
#

import random

KINDS = {}		# name -> function(random.Random) -> Case, or None for no case


def kind(f):
	# a kind named as a function its file has already would take that one's
	# place: every kind that calls it then fails
	if f.__name__ in f.__globals__ or f.__name__ in KINDS:
		raise NameError("cmdfuzz: two functions named %s" % f.__name__)
	KINDS[f.__name__] = f
	return f


class Case:
	"""One run of a shell line in a directory of its own.

	line	what sh(1) runs, the directory current, its standard input the
		file "in"; its output is kept in "out", its diagnostics in "err"
	files	name -> bytes, made there first ("in" is the standard input)
	want	the standard output there must be (bytes), or None: not looked at
	ok	whether the status is to be empty; None: either
	check	a function of a Result for what want and ok cannot say: a string
		is what is wrong
	remake	a function of files -> (want, ok), so that a failure can be cut
		down by taking lines out of its files; None: it is not cut
	"""

	def __init__(self, line, files=None, want=None, ok=None, check=None, remake=None):
		self.line = line
		self.files = {"in": b""}
		self.files.update(files or {})
		self.remake = remake
		if remake is not None:
			want, ok = remake(self.files)
		self.want = want
		self.ok = ok
		self.check = check


class Skip(Exception):
	"""This input has two right answers, or the model does not say."""


ALPHA = "abcxyz"
ODD = "é日🚀ß"
PUNCT = "-_./:,;=+*?[](){}|^$&%#@!~'\"\\<>`"


def word(r, n=6, odd=.08, punct=.08):
	s = ""
	for _ in range(r.randint(1, n)):
		k = r.random()
		if k < odd:
			s += r.choice(ODD)
		elif k < odd + punct:
			s += r.choice(PUNCT)
		elif k < odd + punct + .15:
			s += r.choice("0123456789")
		else:
			s += r.choice(ALPHA)
	return s


def line(r, n=6, **kw):
	if r.random() < .08:
		return ""
	s = r.choice(["", "", "", " ", "\t"])
	for i in range(r.randint(1, n)):
		if i:
			s += r.choice([" ", " ", "\t", "  ", ":"])
		s += word(r, **kw)
	return s


def joinlines(r, ls, nonl=.2):
	"""ls as a file, now and then with no newline at its end"""
	s = "".join(l + "\n" for l in ls)
	if s and r.random() < nonl:
		s = s[:-1]
	return s.encode()


def splitlines(b):
	"""a file's lines without their newlines"""
	s = b.decode()
	if s == "":
		return []
	if s.endswith("\n"):
		s = s[:-1]
	return s.split("\n")


def text(r, nl=12, nonl=.2, **kw):
	return joinlines(r, [line(r, **kw) for _ in range(r.randint(0, nl))], nonl)


def data(r, n=3000):
	"""bytes of any kind: random, runs, text, and sizes about a block's"""
	size = r.choice([0, 1, 2, 511, 512, 513, 1023, 1024, 8191, 8192, 8193, 16385,
		r.randint(0, n), r.randint(0, 60), r.randint(0, 60)])
	k = r.random()
	if k < .3:
		return r.randbytes(size)
	if k < .5:
		return bytes([r.randrange(256)]) * size
	if k < .7:
		t = r.randbytes(r.randint(1, 40))
		return (t * (size // len(t) + 1))[:size]
	b = b""
	while len(b) < size:
		b += (line(r) + "\n").encode()
	return b[:size]


def mutate(r, b, n=None):
	"""b damaged: bits, bytes, numbers at their edges, pieces moved, cut or doubled"""
	b = bytearray(b)
	for _ in range(n or r.choice([1, 1, 2, 3, 8])):
		if not b:
			return r.randbytes(r.randint(0, 20))
		i = r.randrange(len(b))
		if r.random() < .5:
			i = min(i, r.randrange(0, 40) % len(b))	# headers matter most
		k = r.randrange(9)
		if k == 0:
			b[i] ^= 1 << r.randrange(8)
		elif k == 1:
			b[i] = r.randrange(256)
		elif k == 2:
			b[i] = r.choice([0, 0x7f, 0x80, 0xff])
		elif k == 3:
			v = r.choice([0, 1, 0x7fffffff, 0x80000000, 0xffffffff, 0xfffffffe, 0x7fff, 0xffff])
			w = r.choice([2, 4])
			b[i:i + w] = (v & ((1 << 8 * w) - 1)).to_bytes(w, r.choice(["big", "little"]))
		elif k == 4:
			del b[i:i + r.choice([1, 2, 4, 16, 512])]
		elif k == 5:
			b[i:i] = r.randbytes(r.choice([1, 2, 4, 16]))
		elif k == 6:
			del b[i:]
		elif k == 7:
			j = r.randrange(len(b))
			b[i:i] = b[j:j + r.randint(1, 64)]
		else:
			j = i + r.randint(1, 8)
			b[i:j] = bytes([r.choice(b"0179- /\n%\\\"'<>[]{}()")]) * len(b[i:j])
	return bytes(b)


def q(s):
	"""s as one word of sh(1)"""
	if s and all(c.isalnum() and c.isascii() or c in "-_./:," for c in s):
		return s
	return "'" + s.replace("'", "''") + "'"
