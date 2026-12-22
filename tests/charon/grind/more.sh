#!/bin/sh
# more.sh PATHS: run tests of suites the gate does not hold to yet.  They
# are in tmp/wptmore, a checkout tools/ref/wpt-fetch.sh made with a longer
# wpt-suites; what they gave before the work is in tmp/wptm/results.txt.
# Prints passes before and after and what no longer passes; the results
# are in tmp/wptn.
. "$(dirname "$0")/env.sh"
rm -rf tmp/wptn
python3 tools/ref/wptrun.py -j 4 -o tmp/wptn "$ROOT/tmp/wptmore" "$@" > tmp/wptn.log 2>&1
python3 - <<'P'
def L(f):
    return {l.split()[1]: l.split()[0] for l in open(f) if len(l.split()) > 1}
a, b = L('tmp/wptm/results.txt'), L('tmp/wptn/results.txt')
print(len(b), 'run; pass', sum(a.get(t) == 'PASS' for t in b), '->', sum(v == 'PASS' for v in b.values()))
for t in sorted(b):
    if b[t] != 'PASS':
        print('LOST' if a.get(t) == 'PASS' else b[t], t)
P
