#!/bin/bash
#
# tests/host/fs_verbs_test.sh
#
# fs(1) and the typed shell's copy of its verbs (alphabet-fs(1)), where they
# hung, gave the wrong names or said that all was well:
#   - fs write to a disk that fills: each file not written is reported, and
#     fs ends, and fails (it hung after the first);
#   - setroot -c under a filter that leaves out one of the root's elements:
#     what is in it is left out too (it came under a name made of the others);
#     and an expression refused after one ends (it hung);
#   - print, ls, size and bundle to a file that cannot be written fail (they
#     succeeded), as does a walk of a file that cannot be read;
#   - ls -u gives the access time.
#
# Each expression has a few seconds.  Skips (exit 77) with no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/fsverbs.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
mkdir -p "$D/t/sub" "$D/u" "$D/big" "$D/small"
echo 1 > "$D/t/f1"; echo 2 > "$D/t/sub/f2"
echo 1 > "$D/u/f1"; touch -a -t 200102030405 "$D/u/f1"
for i in 0 1 2 3 4 5; do head -c 20000 /dev/zero > "$D/big/f$i"; done
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
run() {	# script: its output in $out
	cat > "$D/run.sh" <<EOF
load std file2chan
fn st {if {\$*} {echo ok} {echo failed}}
cd $T
bind -a '#s' /chan
file2chan /chan/full {} {rerror 'no room at all'} {}
$1
echo END
echo halt > '#c/sysctl'
EOF
	out=$(with_timeout 15 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null 2>&1 | grep -v fsqid)
}
ended() { echo "$out" | grep -q '^END$'; }

run 'memfs -m 60000 small
st fs write small big'
ended && echo "$out" | grep -q '^failed$' && [ "$(echo "$out" | grep -c 'error writing')" = 4 ]
check $? "fs write to a full disk says what it did not write, and fails" "$out"

run 'memfs -m 60000 small
load alphabet
typeset /fs
- {/fs/walk big | /fs/write small}'
ended && [ "$(echo "$out" | grep -c 'error writing')" = 4 ]
check $? "the typed shell's write too" "$out"

run "fs print {filter {not {match b}} {setroot -c a/b/c {walk t}}}"
[ "$out" = $'a\nEND' ]; check $? "setroot -c: an element left out takes what is in it" "$out"
run "fs print {filter {depth 1} {setroot -c a/b/c {walk t}}}"
[ "$out" = $'a\na/b\nEND' ]; check $? "setroot -c cut off by depth" "$out"
run "fs print {setroot -c /a/b {walk t}}"
[ "$out" = $'/\n/a\n/a/b\n/a/b/f1\n/a/b/sub\n/a/b/sub/f2\nEND' ]; check $? "setroot -c whole" "$out"
run "st fs print {compose AoutB {setroot -c a/b {walk t}} {setroot -c a/b {walk t}}}"
ended && echo "$out" | grep -q '^failed$'; check $? "an expression refused ends" "$out"

cmds=
for v in print ls size bundle; do
	cmds="$cmds
st sh -c 'fs $v t > /dev/null'
st sh -c 'fs $v t > /chan/full'"
done
run "$cmds"
[ "$(echo "$out" | grep '^ok$\|^failed$' | tr '\n' ' ')" = "ok failed ok failed ok failed ok failed " ]
check $? "print, ls, size and bundle fail when they cannot write" "$out"

if [ "$(id -u)" != 0 ]; then
	chmod 0 "$D/t/sub/f2"
	run "st sh -c 'fs bundle t > /dev/null'"
	echo "$out" | grep -q '^failed$'; check $? "a file that cannot be read is a failure" "$out"
	chmod 644 "$D/t/sub/f2"
fi

run 'fs ls -u {select f1 u}
fs ls {select f1 u}'
echo "$out" | sed -n 1p | grep -q 2001 && ! echo "$out" | sed -n 2p | grep -q 2001
check $? "ls -u gives the access time" "$out"
[ $rc = 0 ] && echo "PASS: fs_verbs_test"
exit $rc
