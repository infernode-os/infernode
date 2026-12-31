#!/usr/bin/env python3
"""prelude.py: lib/js as Charon puts it together, checked with node and no emulator.

The parts are joined as jsdom.b joins them (at each "// name.js" line of
dom.js), parsed as one script, looked through for functions declared
twice (the later silently wins) and started over stub natives
(prelude.js): what throws at start-up makes every page hang.  Given a
script, runs it there after and prints its value.  With -o it writes the
joined prelude to a file, which idl.js (each interface by its IDL) and
node.js (testharness.js tests that ask nothing of a page) take:
	prelude.py -o p.js; node idl.js p.js tmp/wptsrc/interfaces dom html
	node node.js p.js tmp/wptsrc css/geometry/DOMQuad-001.html
usage: prelude.py [-o FILE] [TEST.js]      from the tree's root
"""
import os, re, subprocess, sys, tempfile
D = os.path.dirname(os.path.abspath(__file__)); L = 'lib/js/'
out = []
for l in open(L + 'dom.js', encoding='utf8').read().split('\n'):
    m = re.match(r'^\s*// ([a-z0-9-]+\.js)$', l)
    if m and os.path.exists(L + m.group(1)): out += open(L + m.group(1), encoding='utf8').read().split('\n')
    else: out.append(l)
seen, bad = set(), 0
for l in out:
    m = re.match(r'(?:async )?function\*? ?(\w+)', l)
    if m:
        if m.group(1) in seen and m.group(1) not in ('act', 'valueof'):	# (each inside another function)
            print('declared twice:', m.group(1)); bad = 1
        seen.add(m.group(1))
if sys.argv[1:2] == ['-o']:
    open(sys.argv[2], 'w', encoding='utf8').write('\n'.join(out)); del sys.argv[1:3]
with tempfile.TemporaryDirectory() as t:
    p = os.path.join(t, 'prelude.js'); open(p, 'w', encoding='utf8').write('\n'.join(out))
    r = subprocess.run(['node', '--check', p], capture_output=True, text=True)
    if r.returncode: print(r.stderr[:1000]); sys.exit(1)
    r = subprocess.run(['node', D + '/prelude.js', p] + sys.argv[1:2], capture_output=True, text=True)
print(len(out), 'lines;', (r.stdout + r.stderr).strip())
sys.exit(1 if bad or not r.stdout.startswith('started') else 0)
