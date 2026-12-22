#!/bin/sh
# alone.sh TEST [N]: run one test alone N times (3), each result a line.
# A test the full run failed goes in wpt-flaky.txt only if it passes
# every time here, on the build that was gated.
. "$(dirname "$0")/env.sh"
n=${2:-3}
while [ $n -gt 0 ]; do
	rm -rf tmp/h
	python3 tools/ref/wptrun.py -j 2 -o tmp/h "$W" "$1" > /dev/null 2>&1
	cat tmp/h/results.txt
	n=$((n-1))
done
