#!/usr/bin/env python3
"""cmp.py WAS IS [TEXT]: the checks that passed in WAS and fail in IS, two of run.js's outputs: a change's losses, or, WAS being Chromium's own editing, what is left to do. With TEXT, those whose page has it, and why."""
import collections, sys
def rd(f): return {(p[0][5:], p[1]): (p[0][:4], p[2] if len(p) > 2 else '') for p in (l.rstrip('\n').split('\t') for l in open(f, errors='replace')) if len(p) > 1}
a, b = rd(sys.argv[1]), rd(sys.argv[2])
l = [k for k in a if a[k][0] == 'PASS' and k in b and b[k][0] != 'PASS']
if len(sys.argv) > 3:
    for k in l:
        if sys.argv[3] in k[0]: print('%s | %s\n    %s' % (k[0], k[1], b[k][1][:700]))
else:
    for p, n in collections.Counter(k[0] for k in l).most_common(): print(n, p)
print(len(l), 'lost;', sum(b[k][0] == 'PASS' and a.get(k, ('',))[0] != 'PASS' for k in b), 'won')
