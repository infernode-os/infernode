#!/bin/sh
# commit.sh MSGFILE: after gate.sh passes, with the changed sources
# staged (git add) and any new flaky tests in wpt-flaky.txt: move the
# baselines to this run, commit and push to the current branch.
# A test in wpt-flaky.txt keeps the line it had in the baseline before
# (it is the full run that is unsure of it, not the test).  The corpus's
# times are left as they were: they measure the machine more than the
# engine.
. "$(dirname "$0")/env.sh"
[ -f "$1" ] || { echo 'usage: commit.sh MSGFILE'; exit 1; }
python3 tools/ref/wptgate.py --flaky tools/ref/baseline/wpt-flaky.txt tools/ref/baseline/wpt-results.txt.gz tmp/wpt/results.txt --update 2>&1 | tail -1
G=$G python3 - <<'PY'
import gzip, os, subprocess
flaky = set()
for l in open('tools/ref/baseline/wpt-flaky.txt'):
    l = l.strip()
    if l and not l.startswith('#'): flaky.add(l.split()[0])
old = {}
for l in gzip.decompress(subprocess.check_output(['git', 'show', 'HEAD:tools/ref/baseline/wpt-results.txt.gz'])).decode().splitlines():
    p = l.split()
    if len(p) > 1: old[p[1]] = l
new = []
for l in gzip.open('tools/ref/baseline/wpt-results.txt.gz', 'rt'):
    l = l.rstrip('\n'); p = l.split()
    if len(p) > 1 and p[1] in flaky and p[1] in old: l = old[p[1]]
    new.append(l)
open(os.environ['G'] + '/wr.txt', 'w').write('\n'.join(new) + '\n')
PY
gzip -9nc "$G/wr.txt" > tools/ref/baseline/wpt-results.txt.gz
python3 tools/ref/corpus.py gate --update tmp/corpus > /dev/null 2>&1
git checkout tools/ref/baseline/corpus-times.txt
python3 tests/charon/grind/gaps.py
git add tools/ref/baseline/wpt-results.txt.gz tools/ref/baseline/corpus-scores.txt docs/CHARON-WPT-GAPS.md
git commit -q -F "$1" || exit 1
b=$(git rev-parse --abbrev-ref HEAD)
for i in 1 2 3 4; do git push -u origin "$b" 2>&1 | tail -1 && break; sleep $((i*2)); done
git log --oneline -1
echo "$(zcat tools/ref/baseline/wpt-results.txt.gz | grep -c '^PASS') pass in the baseline"
