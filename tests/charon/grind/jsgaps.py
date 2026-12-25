#!/usr/bin/env python3
# jsgaps.py: Charon's testharness.js results beside Chrome's and Edge's.
#
#   jsgaps.py [-t] [results.txt]	(tools/ref/wptjs.py's; the baseline)
#
# A line for each directory: the tests, those where every subtest passes
# in Charon and in Chromium, and the subtests Chromium passes that Charon
# does not (counted by page: wpt.fyi gives each page's numbers, not the
# names).  -t: a line for each page with such a gap, the largest first.
# Chromium is the better of the runs browsers.py fetched into tmp/grind.
import collections, glob, gzip, json, os, sys, urllib.parse

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..', '..'))
G = os.path.join(ROOT, 'tmp', 'grind')
a = sys.argv[1:]
pages = '-t' in a
a = [x for x in a if x != '-t']
path = a[0] if a else os.path.join(ROOT, 'tools/ref/baseline/wptjs')
runs = [json.load(open(r['file'])) for r in json.load(open(os.path.join(G, 'runs.json')))]
ours = {}	# page: [passed, subtests, harness]
for l in (l for p in (sorted(glob.glob(path + '/*.gz')) if os.path.isdir(path) else [path])
          for l in (gzip.open if p.endswith('.gz') else open)(p, 'rt', encoding='utf-8', newline='\n')):
    st, _, rest = l.rstrip('\n').partition(' ')
    if st == 'H':
        h, _, t = rest.partition(' ')
        ours[t] = [0, 0, h]
    else:
        c = ours[rest.split('\t')[0]]
        c[1] += 1
        c[0] += st == 'PASS'
dirs, gap = collections.defaultdict(collections.Counter), []
for t, (p, n, h) in ours.items():
    d = dirs['/'.join(t.split('/')[:2])]
    d['pages'] += 1
    whole = h == 'OK' and p == n
    d['ours'] += whole
    best = None
    for r in runs:
        s = r.get('/' + t) or r.get('/' + urllib.parse.unquote(t))
        if s:
            k = (s['c'][0], s['s'] == 'O' and s['c'][0] == s['c'][1])
            best = max(best or k, k)
    if best is None:
        d['unknown'] += 1
        continue
    d['chrome'] += best[1]
    d['both'] += best[1] and whole
    d['ahead'] += whole and not best[1]
    if best[0] > p:
        d['gap'] += best[0] - p
        gap.append((best[0] - p, t, p, best[0], h))
    d['sub'] += p
    d['csub'] += best[0]
if pages:
    for g, t, p, c, h in sorted(gap, key=lambda x: (-x[0], x[1])):
        print('%6d %6d/%-6d %-8s %s' % (g, p, c, h, t))
    sys.exit(0)
tot = collections.Counter()
for d in dirs.values():
    tot.update(d)
print('%-30s %6s %18s %18s %9s %9s %7s %6s' % ('', 'pages', 'whole: Charon', 'Chromium', 'subtests', 'Chromium', 'gap', 'ahead'))
for k, d in sorted(dirs.items(), key=lambda x: -x[1]['gap']) + [('TOTAL', tot)]:
    print('%-30s %6d %18d %18d %9d %9d %7d %6d' % (k, d['pages'], d['ours'], d['chrome'], d['sub'], d['csub'], d['gap'], d['ahead']))
print('pages in no run of theirs: %d' % tot['unknown'])
