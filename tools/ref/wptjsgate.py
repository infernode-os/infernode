#!/usr/bin/env python3
"""wptjsgate.py - fail if a testharness.js subtest that passed no longer does.

    tools/ref/wptjsgate.py [--flaky FILE] [--again FILE] [--update] baseline results.txt

As wptgate.py for wptjs.py's results, by subtest.  A subtest that passed
in the baseline and does not now, or is not there, is a regression; so is
a test that gave a result and now crashes.  --flaky names tests (a path a
line) whose subtests are not held.  --again is another run's results, of
the pages that lost one, alone: a subtest that passed in it is not lost
but named.  --update writes the results over the baseline.

The baseline is a directory with a file for each directory of tests, so
that a change that gains a few tests rewrites a few small files.
"""
import argparse, collections, glob, gzip, os, sys


def load(path):
    res = {}
    for p in sorted(glob.glob(path + '/*.gz')) if os.path.isdir(path) else [path]:
        for l in (gzip.open if p.endswith('.gz') else open)(p, 'rt', encoding='utf-8', newline='\n'):
            st, _, rest = l.rstrip('\n').partition(' ')
            if st == 'H':
                st, _, rest = rest.partition(' ')
            res[rest] = st
    return res


ap = argparse.ArgumentParser()
ap.add_argument('--flaky')
ap.add_argument('--again')
ap.add_argument('--update', action='store_true')
ap.add_argument('baseline')
ap.add_argument('results')
a = ap.parse_args()
now = load(a.results)
if a.update:
    files = collections.defaultdict(list)
    for l in open(a.results, encoding='utf-8', newline='\n'):
        t = l.split('\t')[0].split('?')[0].split(' ', 2 if l.startswith('H ') else 1)[-1].strip()
        files['_'.join(t.split('/')[:-1][:2]) + '.txt.gz'].append(l)
    os.makedirs(a.baseline, exist_ok=True)
    for p in set(os.listdir(a.baseline)) - set(files):
        os.remove(os.path.join(a.baseline, p))
    n = 0
    for p, ls in files.items():
        p, b = os.path.join(a.baseline, p), ''.join(ls).encode('utf-8')
        if os.path.exists(p) and gzip.open(p).read() == b:
            continue
        n += 1
        with open(p, 'wb') as g, gzip.GzipFile('', 'wb', 9, g, 0) as z:
            z.write(b)
    print('baseline written: %d lines, %d of %d files changed' % (len(now), n, len(files)))
    sys.exit(0)
base = load(a.baseline)
skip = set()
if a.flaky:
    skip = {l.split('#')[0].strip() for l in open(a.flaky)} - {''}
lost = [k for k, st in base.items() if k.split('\t')[0] not in skip and now.get(k) != st and
        (st == 'PASS' or st == 'OK' and now.get(k) in (None, 'CRASH', 'NORESULT'))]
if a.again:
    alone = load(a.again)
    ok = [k for k in lost if alone.get(k) == base[k]]
    for k in ok:
        print('PASSED ALONE %s' % k)
    lost = [k for k in lost if k not in set(ok)]
gain = sum(st == 'PASS' and base.get(k) != 'PASS' for k, st in now.items())
for k in lost:
    print('REGRESSION %s %s' % (now.get(k, 'GONE'), k))
p = lambda r: sum(v == 'PASS' for v in r.values())
print('subtests passing: %d, the baseline %d; %d lost, %d newly pass' % (p(now), p(base), len(lost), gain))
sys.exit(1 if lost else 0)
