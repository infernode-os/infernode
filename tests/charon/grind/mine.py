#!/usr/bin/env python3
"""mine.py MESSAGES [SUBSTR...]: the failing checks of the script pages Chromium passes more of, with what each said
(a wptjs.py run's messages.txt); '=' before a page Chromium passes all of."""
import json,os,re,sys
d=json.load(open(os.environ.get('CHROMEJSON','tmp/grind/chrome-159.0.8154.59-linux.json')));d=d if '/' in str(list(d)[0]) else d.get('results',d)
pages={}
for l in open(sys.argv[1],errors='replace'):
    if '\t' not in l: continue
    p,m=l.rstrip('\n').split('\t',1)
    if sys.argv[2:] and not any(s in p for s in sys.argv[2:]): continue
    if re.search(r': PASS\b',m): continue
    pages.setdefault(p,[]).append(m)
for p,ms in pages.items():
    c=d.get('/'+p)
    if not c or not c.get('c'): print('?',p,len(ms)); continue
    a,b=c['c']; f=len([m for m in ms if not m.startswith('\\n')])
    if b-a>=f: continue
    print('=' if a==b else '%d/%d'%(a,b),p)
    for m in ms[:12]: print('     ',m[:230])
