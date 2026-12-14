#!/bin/sh
# fullrun.sh: the gate's two runs, every suite of tools/ref/wpt-suites
# then the corpus, each logged: tmp/wptrun.log ends RUNDONE and
# tmp/corpus.log CORPUSDONE.  Run it in the background (nohup ... &) and
# while it runs build nothing into dis/, edit nothing it reads and run
# no other emulator.  gate.sh reads the results.
. "$(dirname "$0")/env.sh"
suites=$(grep -v '^#' tools/ref/wpt-suites | grep -v '^$' | tr '\n' ' ')
rm -f tmp/wptrun.log tmp/corpus.log
rm -rf tmp/wpt
python3 tools/ref/wptrun.py -j 4 -o tmp/wpt "$W" $suites > tmp/wptrun.log 2>&1
echo RUNDONE >> tmp/wptrun.log
rm -rf tmp/corpus
python3 tools/ref/corpus.py run tmp/corpus-src tmp/corpus > tmp/corpus.log 2>&1
echo CORPUSDONE >> tmp/corpus.log
