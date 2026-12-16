#!/bin/sh
# reg.sh DIR-OR-TEST...: run those tests and list every one whose result
# differs from the last full run (tmp/wpt/results.txt).  Under load some
# fail that pass alone: check a loss with one.sh before believing it.
. "$(dirname "$0")/env.sh"
rm -rf tmp/reg
python3 tools/ref/wptrun.py -j 8 -o tmp/reg "$W" "$@" 2>&1 | tail -1
python3 - <<'PY'
old = {}
for l in open('tmp/wpt/results.txt'):
    p = l.split(); old[p[1]] = p[0]
for l in open('tmp/reg/results.txt'):
    p = l.split()
    if old.get(p[1]) != p[0]:
        print(old.get(p[1]), '->', l.strip())
PY
