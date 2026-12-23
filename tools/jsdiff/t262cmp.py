#!/usr/bin/env python3
# t262cmp.py - test262 as InferNode's engine and V8 each did it, test by
# test: what V8 passes and the engine fails is the gap that matters to
# pages (docs/JS-ENGINE.md, "Conformance against V8").
#
#	t262cmp.py T262DIR OURS V8 [-d depth] [-l]
#
# T262DIR is the test262 checkout both ran.  OURS is a directory of
# fail lists from tests/js/t262 (-f): DIR.fail from a run (-r) of
# test/DIR and p.DIR.fail from a parse-only run (the negative syntax
# tests, which a run skips).  V8 is a directory of v8.DIR.json from
# test262-harness --reporter=json --reporter-keys=file,result,scenario
# (node).  A test passes for V8 when every scenario it ran passed.
#
# Prints, by directory: tests, the engine's passes, V8's, those V8
# passes and the engine does not, and the reverse; -l lists the gap's
# tests.

import argparse, collections, json, os, re, sys

# tests/js/t262.b's: proposals no browser ships, and what it does not run
SKIPPED = {'decorators', 'import-defer', 'source-phase-imports', 'source-phase-imports-module-source',
	'Temporal', 'ShadowRealm', 'joint-iteration', 'iterator-chunking', 'iterator-includes',
	'Iterator.prototype.join', 'import-bytes', 'await-dictionary', 'error-stack-accessor',
	'immutable-arraybuffer'}
RUNSKIP = {'cross-realm', 'Atomics', 'SharedArrayBuffer'}

def meta(src):
	m = re.search(r'/\*---(.*?)---\*/', src, re.S)
	feats, flags, negparse = set(), set(), False
	if m:
		y = m.group(1)
		f = re.search(r'features:\s*\[(.*?)\]', y, re.S)
		if f:
			feats = {x.strip() for x in f.group(1).split(',') if x.strip()}
		else:
			f = re.search(r'features:\s*\n((?:\s*-\s*.*\n)+)', y)
			if f:
				feats = {x.strip()[1:].strip() for x in f.group(1).splitlines() if x.strip()}
		f = re.search(r'flags:\s*\[(.*?)\]', y, re.S)
		if f:
			flags = {x.strip() for x in f.group(1).split(',') if x.strip()}
		n = re.search(r'negative:\s*\n\s*phase:\s*(\w+)', y)
		if n and n.group(1) in ('parse', 'early'):
			negparse = True
	return feats, flags, negparse

def faillist(path, root):
	s = set()
	if not os.path.exists(path):
		return None
	for ln in open(path, encoding='utf-8', errors='replace'):
		p = ln.split(': ', 1)[0].strip()
		i = p.find('/test/')
		if i >= 0:
			s.add(p[i + 1:])
	return s

def main():
	ap = argparse.ArgumentParser()
	ap.add_argument('t262'); ap.add_argument('ours'); ap.add_argument('v8')
	ap.add_argument('-d', type=int, default=2)
	ap.add_argument('-l', action='store_true')
	a = ap.parse_args()
	rows = collections.OrderedDict()
	gap = []
	tot = collections.Counter()
	for top in ['language', 'built-ins', 'annexB', 'intl402', 'staging']:
		run = faillist(os.path.join(a.ours, top + '.fail'), a.t262)
		parse = faillist(os.path.join(a.ours, 'p.' + top + '.fail'), a.t262)
		vf = os.path.join(a.v8, 'v8.' + top + '.json')
		if run is None or not os.path.exists(vf):
			print('t262cmp: %s: no results' % top, file=sys.stderr)
			continue
		v8 = {}
		for r in json.load(open(vf)):
			v8[r['file']] = v8.get(r['file'], True) and r['result']['pass']
		for dp, dn, fn in os.walk(os.path.join(a.t262, 'test', top)):
			for f in sorted(fn):
				if not f.endswith('.js') or '_FIXTURE' in f:
					continue
				rel = os.path.relpath(os.path.join(dp, f), a.t262)
				src = open(os.path.join(dp, f), encoding='utf-8', errors='replace').read()
				feats, flags, negparse = meta(src)
				key = '/'.join(rel.split('/')[1:1 + a.d])
				if feats & SKIPPED:
					ours = None
				elif negparse:
					ours = None if parse is None else rel not in parse
				elif feats & RUNSKIP or 'CanBlockIsTrue' in flags:
					ours = None
				else:
					ours = rel not in run
				v = v8.get(rel)
				c = rows.setdefault(key, collections.Counter())
				c['tests'] += 1
				if ours is None or v is None:
					c['notrun'] += 1
					continue
				c['both run'] += 1
				c['ours'] += ours
				c['v8'] += v
				if v and not ours:
					c['gap'] += 1
					gap.append(rel)
				if ours and not v:
					c['ahead'] += 1
		tot.update({k: sum(c[k] for kk, c in rows.items() if kk.startswith(top)) for k in ['tests', 'both run', 'ours', 'v8', 'gap', 'ahead']})
	print('%-48s %6s %6s %6s %6s %5s %5s' % ('directory', 'tests', 'run', 'ours', 'v8', 'gap', 'ahead'))
	for k, c in sorted(rows.items(), key=lambda kv: -kv[1]['gap']):
		if c['gap'] or c['ahead']:
			print('%-48s %6d %6d %6d %6d %5d %5d' % (k, c['tests'], c['both run'], c['ours'], c['v8'], c['gap'], c['ahead']))
	t = collections.Counter()
	for c in rows.values():
		t.update(c)
	print('%-48s %6d %6d %6d %6d %5d %5d' % ('total', t['tests'], t['both run'], t['ours'], t['v8'], t['gap'], t['ahead']))
	if a.l:
		print()
		for g in gap:
			print(g)

main()
