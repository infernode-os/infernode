#!/usr/bin/env python3
"""wptjsgate.py - fail if a testharness.js subtest that passed no longer does.

    tools/ref/wptjsgate.py [--flaky FILE] [--update] baseline results.txt

As wptgate.py for wptjs.py's results, by subtest.  A subtest that passed
in the baseline and does not now, or is not there, is a regression; so is
a test that gave a result and now crashes.  --flaky names tests (a path a
line) whose subtests are not held.  --update writes the results over the
baseline.
"""
import argparse, gzip, shutil, sys


def load(path):
    res = {}
    with (gzip.open if path.endswith('.gz') else open)(path, 'rt') as f:
        for l in f:
            st, _, rest = l.rstrip('\n').partition(' ')
            if st == 'H':
                st, _, rest = rest.partition(' ')
            res[rest] = st
    return res


ap = argparse.ArgumentParser()
ap.add_argument('--flaky')
ap.add_argument('--update', action='store_true')
ap.add_argument('baseline')
ap.add_argument('results')
a = ap.parse_args()
now = load(a.results)
if a.update:
    with open(a.results, 'rb') as f, open(a.baseline, 'wb') as g, gzip.GzipFile('', 'wb', 9, g, 0) as z:
        shutil.copyfileobj(f, z)
    print('baseline written: %d lines' % len(now))
    sys.exit(0)
base = load(a.baseline)
skip = set()
if a.flaky:
    skip = {l.split('#')[0].strip() for l in open(a.flaky)} - {''}
lost = [k for k, st in base.items() if k.split('\t')[0] not in skip and now.get(k) != st and
        (st == 'PASS' or st == 'OK' and now.get(k) in (None, 'CRASH', 'NORESULT'))]
gain = sum(st == 'PASS' and base.get(k) != 'PASS' for k, st in now.items())
for k in lost:
    print('REGRESSION %s %s' % (now.get(k, 'GONE'), k))
p = lambda r: sum(v == 'PASS' for v in r.values())
print('subtests passing: %d, the baseline %d; %d lost, %d newly pass' % (p(now), p(base), len(lost), gain))
sys.exit(1 if lost else 0)
