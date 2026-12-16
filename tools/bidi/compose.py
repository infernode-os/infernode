#!/usr/bin/env python3
"""compose.py - lib/bidi/compose from the Unicode Character Database.

    tools/bidi/compose.py UnicodeData.txt CompositionExclusions.txt

lib/bidi/compose: "first second composite" in hex, sorted by first then
second, for every canonical decomposition into two characters whose
composite is not excluded from composition (Full_Composition_Exclusion:
the exclusions file, singletons, and non-starters).  Shaping composes a
letter and the mark after it to the one character a font draws them as,
as Unicode's canonical composition (UAX 15) would.
"""
import sys

ccc = {}
dec = {}
for line in open(sys.argv[1], encoding='utf-8'):
    f = line.split(';')
    cp = int(f[0], 16)
    ccc[cp] = int(f[3])
    d = f[5].strip()
    if d and not d.startswith('<'):
        dec[cp] = [int(x, 16) for x in d.split()]
excl = set()
for line in open(sys.argv[2], encoding='utf-8'):
    line = line.split('#')[0].strip()
    if line:
        excl.add(int(line, 16))
rows = []
for cp, d in dec.items():
    if len(d) != 2 or cp in excl or ccc.get(cp, 0) != 0 or ccc.get(d[0], 0) != 0:
        continue
    rows.append((d[0], d[1], cp))
rows.sort()
with open('lib/bidi/compose', 'w') as out:
    out.write('# canonical compositions of two characters, from UnicodeData.txt less CompositionExclusions.txt, singletons and non-starters: first second composite\n')
    for r in rows:
        out.write('%X %X %X\n' % r)
