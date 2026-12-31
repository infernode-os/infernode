#!/bin/bash
#
# tests/host/git_damage_test.sh
#
# git/commit in a repository some of which cannot be read.  A branch whose
# file was empty, as a write that failed leaves it, or could not be read,
# was taken for one with no commit yet: the commit had no parent, was
# written over the branch, and the history was no branch's.  An index read
# in part was taken for the whole, and the commit removed the other files.
# Each is refused, saying why, and the repository is as it was.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/gitdmg.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
cat > "$D/run.sh" <<E2
load std file2chan
bind -b '#s' /chan
file2chan /chan/bad {rerror 'bad block'} {rerror 'bad block'} {}
cd $T
fn commit { if {cmd/git/commit -m again $T/\$1 >[2] err.\$1} {echo \$1 committed} {echo \$1 refused} }
for i in good empty unread index {
	cmd/git/init $T/\$i
	echo one > \$i/a; echo two > \$i/b
	cmd/git/add $T/\$i/a; cmd/git/add $T/\$i/b
	cmd/git/commit -m first $T/\$i
	cp \$i/.git/refs/heads/main main.\$i
	echo three > \$i/b
	cmd/git/add $T/\$i/b
}
line=\`{sed 1q index/.git/inferno-index}
line=\$"line^'
'
file2chan /chan/half {if {~ \${rget offset} 0} {rread \$line} {rerror 'bad block'}} {rerror 'bad block'} {}
commit good
cp /dev/null empty/.git/refs/heads/main
commit empty
bind /chan/bad unread/.git/refs/heads/main
commit unread
unmount unread/.git/refs/heads/main
bind /chan/half index/.git/inferno-index
commit index
echo finished
echo halt > '#c/sysctl'
E2
SDL_VIDEODRIVER=dummy with_timeout 40 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" < /dev/null > "$D/log" 2>&1
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
grep -q '^good committed' "$D/log" && ! cmp -s "$D/main.good" "$D/good/.git/refs/heads/main"; check $? "a commit where nothing is wrong" "$(cat "$D/err.good")"
grep -q '^empty refused' "$D/log" && grep -q 'refs/heads/main is damaged' "$D/err.empty" && [ ! -s "$D/empty/.git/refs/heads/main" ]; check $? "a branch whose file is empty" "$(cat "$D/empty/.git/refs/heads/main" "$D/err.empty")"
grep -q '^unread refused' "$D/log" && grep -q 'bad block' "$D/err.unread" && cmp -s "$D/main.unread" "$D/unread/.git/refs/heads/main"; check $? "a branch whose file cannot be read" "$(cat "$D/err.unread")"
grep -q '^index refused' "$D/log" && grep -q 'bad block' "$D/err.index" && cmp -s "$D/main.index" "$D/index/.git/refs/heads/main"; check $? "an index read in part" "$(cat "$D/err.index"; grep -A2 'again' "$D/log" | tail -2)"
grep -q '^finished' "$D/log"; check $? "every command ended" "$(tail -3 "$D/log")"
[ $rc = 0 ] && echo "PASS: git_damage_test"
exit $rc
