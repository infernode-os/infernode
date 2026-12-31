#!/usr/bin/env python3
"""Make fuzz_dis_link's seeds: mklinkseeds.py outdir, from a built tree.

Each is a pair of small modules as fuzz_dis_link.c takes them: one that
calls the other as it is, that with a change of each kind, and two whose
types differ and fold to one 32-bit signature (tests/link_digest_test.b).
"""
import os, sys

root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "dis")
out = sys.argv[1]
PAIRS = [	# called, caller
	("tests/link_digest_a.dis", "tests/link_digest_test.dis"),
	("lib/arg.dis", "echo.dis"),
	("tests/link_digest_a.dis", "tests/link_digest_a.dis"),
]
os.makedirs(out, exist_ok=True)
n = 0
for a, b in PAIRS:
	try:
		m, u = [open(os.path.join(root, f), "rb").read() for f in (a, b)]
	except OSError as e:
		sys.exit("mklinkseeds: %s" % e)
	for flags in range(8):
		for ch in (b"", *[bytes([0, k*17 & 255, k, k*37 & 255]) for k in range(8)]):
			if flags & 2 and ch and ch[2] > 1:
				continue
			d = bytes([flags, len(ch)//4]) + len(m).to_bytes(3, "little") + m + u + ch
			open(os.path.join(out, "%02d-%d-%s.bin" % (n, flags, ch[2] if ch else "asis")), "wb").write(d)
	n += 1
