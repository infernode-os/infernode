#!/usr/bin/env python3
# browsers.py: what other browsers make of the tests Charon is held to.
#
#   browsers.py fetch [PRODUCT...]   latest stable runs from wpt.fyi
#                                    (chrome edge by default) into tmp/grind
#   browsers.py make                 browsers.txt.gz from those, for the
#                                    tests in the baseline
#   browsers.py gaps [-a]            the tests Charon fails that Chromium
#                                    passes (-a: every failure, each with
#                                    what the browsers did)
#
# browsers.txt.gz: a line per test, its path then one word per run
# (P pass, F fail, - not in that run); its first line, '#' then the runs.
# wpt.fyi's runs are of its own WPT revision, not tools/ref/wpt-commit's:
# a test changed since can disagree.  Chromium here is a test that either
# Chrome or Edge passes.
import gzip, json, os, sys, urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..', '..'))
G = os.path.join(ROOT, 'tmp', 'grind')
DATA = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'browsers.txt.gz')
BASE = os.path.join(ROOT, 'tools', 'ref', 'baseline', 'wpt-results.txt.gz')

def get(url):
    with urllib.request.urlopen(url, timeout=120) as r:
        b = r.read()
    if b[:2] == b'\x1f\x8b':
        b = gzip.decompress(b)
    return b

def fetch(products):
    os.makedirs(G, exist_ok=True)
    runs = []
    for p in products:
        q = 'https://wpt.fyi/api/runs?label=master&label=stable&max-count=1&product=' + p
        r = json.loads(get(q))[0]
        name = '%s-%s-%s' % (r['browser_name'], r['browser_version'], r['os_name'])
        path = os.path.join(G, name + '.json')
        open(path, 'wb').write(get(r['results_url']))
        runs.append({'name': name, 'revision': r['full_revision_hash'], 'file': path})
        print(name, r['full_revision_hash'][:10])
    json.dump(runs, open(os.path.join(G, 'runs.json'), 'w'), indent=1)

def baseline():
    r = {}
    for l in gzip.open(BASE, 'rt'):
        p = l.split()
        if len(p) > 1:
            r[p[1]] = p[0]
    return r

def make():
    runs = json.load(open(os.path.join(G, 'runs.json')))
    res = []
    for r in runs:
        res.append(json.load(open(r['file'])))
    base = baseline()
    with gzip.open(DATA, 'wt', compresslevel=9) as f:
        f.write('# ' + ' '.join('%s@%s' % (r['name'], r['revision'][:10]) for r in runs) + '\n')
        for t in sorted(base):
            w = []
            for d in res:
                s = d.get('/' + t)
                w.append('-' if s is None else ('P' if s['s'] == 'P' else 'F'))
            f.write(t + ' ' + ' '.join(w) + '\n')
    print('wrote', DATA)

def load():
    runs, r = [], {}
    for l in gzip.open(DATA, 'rt'):
        if l.startswith('#'):
            runs = l[1:].split()
            continue
        p = l.split()
        r[p[0]] = p[1:]
    return runs, r

def gaps(all):
    runs, br = load()
    for t, s in sorted(baseline().items()):
        if s == 'PASS':
            continue
        b = br.get(t, [])
        if all:
            print(t, s, ' '.join(b))
        elif 'P' in b:
            print(t)

if __name__ == '__main__':
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__ or 'usage: browsers.py fetch|make|gaps')
    if a[0] == 'fetch':
        fetch(a[1:] or ['chrome', 'edge'])
    elif a[0] == 'make':
        make()
    elif a[0] == 'gaps':
        gaps('-a' in a)
    else:
        sys.exit('usage: browsers.py fetch|make|gaps')
