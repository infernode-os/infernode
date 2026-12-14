#!/bin/sh
# gate.sh: once fullrun.sh is done, the two gates against the baselines
# (what CI's wpt.yml checks), and the snapshot of the sources gated
# compared with the tree (snap.sh made it).  Exit status 0 only if all hold.
. "$(dirname "$0")/env.sh"
grep -q RUNDONE tmp/wptrun.log 2>/dev/null && grep -q CORPUSDONE tmp/corpus.log 2>/dev/null || { echo 'fullrun.sh has not finished'; exit 1; }
rc=0
python3 tools/ref/wptgate.py --flaky tools/ref/baseline/wpt-flaky.txt tools/ref/baseline/wpt-results.txt.gz tmp/wpt/results.txt || rc=1
python3 tools/ref/corpus.py gate tmp/corpus || rc=1
if [ -d "$G/gate" ]; then
	(cd "$G/gate" && find . -type f) | while read f; do
		cmp -s "$G/gate/$f" "$f" || echo "changed since gated: $f"
	done | grep . && rc=1
fi
exit $rc
