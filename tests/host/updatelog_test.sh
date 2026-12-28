#!/bin/bash
#
# tests/host/updatelog_test.sh
#
# install/updatelog on a tree that has not changed logs nothing, every
# time.  fsproto(2) looked for a read error in the proto file while the
# process it had started was reading it, which threw away what that had
# read: about one run in four, compiled, the proto was empty, and every
# file in the log was logged as removed.  A proto that cannot be read to
# its end is an error, and nothing is logged.
#
# Skips (exit 77) with no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/readfault.dis" ] || { echo "SKIP: tests not built"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/updlog.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }

mkdir -p "$D/s/d"
for i in 1 2 3 4 5; do echo $i > "$D/s/d/f$i"; done
echo + > "$D/p"
awk 'BEGIN { for(i = 0; i < 2000; i++) printf "# a comment, %d\n", i; print "+" }' > "$D/long"
: > "$D/log"
cat > "$D/run.sh" <<E2
load std; bind -b '#s' /chan
cd $T
install/updatelog -p p -r s log > d1 >[2] /dev/null
cat d1 >> log
for i in \`{seq 1 200} { install/updatelog -p p -r s log >[2] /dev/null | cat >> again }
install/updatelog -p long -r s log > whole; echo \$status > st.whole
/dis/tests/readfault.dis long 8192 bad.long
sh -c {install/updatelog -p /chan/bad.long -r s log} > cut >[2] err.cut; echo \$status > st.cut
echo finished
echo halt > '#c/sysctl'
E2
with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" < /dev/null > "$D/out" 2>&1
grep -q '^finished' "$D/out"; check $? "it finishes" "$(tail -3 "$D/out")"
[ "$(grep -c ' a d' "$D/log")" = 6 ]; check $? "a new tree is logged whole" "$(cat "$D/log")"
[ -f "$D/again" ] && [ ! -s "$D/again" ]; check $? "200 more runs log nothing" "$(grep -c . "$D/again") lines: $(head -2 "$D/again")"
[ -z "$(cat "$D/st.whole")" ] && [ ! -s "$D/whole" ]; check $? "nor with a long proto" "$(head -2 "$D/whole")"
[ -n "$(cat "$D/st.cut")" ] && [ ! -s "$D/cut" ]; check $? "a proto that cannot be read is an error, and logs nothing" "$(head -2 "$D/cut" "$D/err.cut")"
[ $rc = 0 ] && echo "PASS: updatelog_test"
exit $rc
