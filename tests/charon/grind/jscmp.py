#!/usr/bin/env python3
"""jscmp.py NEW [OLD]: the checks two runs of wptjs.py (their results.txt) differ in; OLD is the last full run's."""
import sys
def rd(f):
    d = {}
    for l in open(f, encoding='utf8', errors='replace'):
        a, _, b = l.rstrip('\n').partition(' '); d[b] = a
    return d
n = rd(sys.argv[1]); o = rd(sys.argv[2] if len(sys.argv) > 2 else 'tmp/wptjs/results.txt')
print(len(n), 'checks', sum(v == 'PASS' for v in n.values()), 'pass')
for w, l in (('lost', [k for k in n if n[k] != 'PASS' and o.get(k) == 'PASS']), ('gained', [k for k in n if n[k] == 'PASS' and o.get(k) != 'PASS'])):
    print(w, len(l)); print('\n'.join('  ' + x[:200] for x in l[:30]))
