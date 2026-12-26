#!/usr/bin/env python3
# gaps.py: docs/CHARON-WPT-GAPS.md from the baseline, browsers.txt.gz and
# causes.txt: every test Charon fails, grouped by why, each marked with
# what Chrome and Edge did.  -o FILE writes elsewhere; - is stdout.
import gzip, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..', '..'))

def main():
    out = os.path.join(ROOT, 'docs', 'CHARON-WPT-GAPS.md')
    if '-o' in sys.argv:
        out = sys.argv[sys.argv.index('-o') + 1]
    base = {}
    for l in gzip.open(os.path.join(ROOT, 'tools/ref/baseline/wpt-results.txt.gz'), 'rt'):
        p = l.split()
        if len(p) > 1:
            base[p[1]] = p[0]
    runs, br = [], {}
    for l in gzip.open(os.path.join(HERE, 'browsers.txt.gz'), 'rt'):
        if l.startswith('#'):
            runs = l[1:].split()
            continue
        p = l.split()
        br[p[0]] = p[1:]
    causes = []
    for l in open(os.path.join(HERE, 'causes.txt'), encoding='utf-8'):
        if l.startswith('#') or '\t' not in l:
            continue
        k, c = l.rstrip('\n').split('\t', 1)
        causes.append((k, c))
    def cause(t):
        best = None
        for k, c in causes:
            if t == k or t.startswith(k) and (best is None or len(k) > len(best[0])):
                best = (k, c)
        return best[1] if best else 'unknown: not looked into yet'
    fails = sorted(t for t, s in base.items() if s != 'PASS')
    groups = {}
    for t in fails:
        c = cause(t)
        kind = c.split(':', 1)[0]
        if kind == 'unknown' and 'P' not in br.get(t, []):
            kind = 'both'
            c = 'both: fails in Chrome and Edge too; not looked into'
        groups.setdefault(kind, []).append((t, c))
    def chromium(t):
        return 'P' in br.get(t, [])
    order = ['bug', 'unknown', 'feature', 'decision', 'harness', 'subpixel', 'conflict', 'both']
    title = {
        'bug': 'Bugs, known', 'unknown': 'Not looked into yet (Chromium passes)', 'feature': 'Features Charon lacks',
        'decision': "Needs the user's decision (data, fonts)", 'harness': 'Needs more of the test harness',
        'subpixel': 'Sub-pixel placement (held)', 'conflict': 'Cannot pass with the tests beside them',
        'both': 'Failing in Chromium too',
    }
    npass = sum(1 for s in base.values() if s == 'PASS')
    nchrom = sum(1 for t in fails if chromium(t))
    w = []
    w.append('# What Charon fails of web-platform-tests')
    w.append('')
    w.append('Made by `tests/charon/grind/gaps.py` from the baseline '
             '(`tools/ref/baseline/wpt-results.txt.gz`), what Chrome and Edge did '
             '(`tests/charon/grind/browsers.txt.gz`: %s) and the causes recorded in '
             '`tests/charon/grind/causes.txt`. Do not edit it: edit those and run gaps.py.' % ', '.join(runs))
    w.append('')
    w.append('Charon passes %d of %d. Of the %d it fails, %d pass in Chrome or Edge '
             '(**C** below); the rest fail there too.' % (npass, len(base), len(fails), nchrom))
    w.append('')
    w.append('| Why | Tests | Chromium passes |')
    w.append('|---|---|---|')
    for k in order + sorted(set(groups) - set(order)):
        if k in groups:
            g = groups[k]
            w.append('| %s | %d | %d |' % (title.get(k, k), len(g), sum(1 for t, c in g if chromium(t))))
    for k in order + sorted(set(groups) - set(order)):
        if k not in groups:
            continue
        w.append('')
        w.append('## ' + title.get(k, k))
        w.append('')
        bycause = {}
        for t, c in groups[k]:
            bycause.setdefault(c, []).append(t)
        for c in sorted(bycause):
            ts = bycause[c]
            text = c.split(':', 1)[1].strip() if ':' in c else c
            w.append('- %s (%d)' % (text[0].upper() + text[1:] if text else text, len(ts)))
            for t in ts:
                w.append('  - %s`%s`' % ('**C** ' if chromium(t) else '', t))
    s = '\n'.join(w) + '\n'
    if out == '-':
        sys.stdout.write(s)
    else:
        open(out, 'w', encoding='utf-8').write(s)
        print('wrote', out, len(fails), 'failing,', nchrom, 'Chromium passes')

main()
