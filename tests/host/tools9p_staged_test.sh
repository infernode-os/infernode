#!/bin/sh
#
# tools9p_staged_test.sh — a tool that writes says so when what it wrote
# is only staged.
#
# A write under a grant goes to the activity's overlay, and reaches the
# folder when the user applies it.  write said "wrote 3 bytes to
# /n/board/claims/3" of it: agents on several machines each took a job
# that way and reported success, and no other could see any claim
# (docs/AGENT-LAB.md, board).  Through tools9p, as an agent's calls go:
# write and edit say the change is staged, and it is (the folder's file is
# as it was, a later call of the agent's reads the new one); of the
# scratch, which is the agent's own, they say nothing.
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in tools9p.dis tools/write.dis tools/edit.dis tools/read.dis; do
	[ -f "$ROOT/dis/veltro/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

LOG=$(mktemp)
D="$ROOT/usr/stagedtest.$$"
EMUPID=
trap 'rm -rf "$D" "$LOG"; [ -n "$EMUPID" ] && kill "$EMUPID" 2>/dev/null; true' EXIT HUP INT TERM
mkdir -p "$D"
echo 'as it was' > "$D/a.txt"
P="/usr/stagedtest.$$"

# (an activity number of the test's own, so that its overlay is)
cat > "$D/drive" <<EOF
load std
fn call {echo '@@' \$1; echo \$2 > /tool/\$1/ctl; cat /tool/\$1/ctl; echo}
/dis/veltro/tools9p.dis -a 9$$ -p $P:rw read write edit
sleep 1
call write '$P/a.txt changed'
call edit '$P/a.txt changed edited'
call read $P/a.txt
call write '/tmp/veltro/scratch/s.txt mine'
echo '@@DONE'
EOF
"$EMU" -c1 -r"$ROOT" /dis/sh.dis "$P/drive" </dev/null >"$LOG" 2>&1 &
EMUPID=$!
i=0
while [ $i -lt 40 ] && ! grep -q '@@DONE' "$LOG"; do sleep 0.5; i=$((i + 1)); done
kill "$EMUPID" 2>/dev/null
wait "$EMUPID" 2>/dev/null
EMUPID=
rm -rf "$ROOT/tmp/veltro/cow/9$$-"* "$ROOT/tmp/veltro/scratch/9$$"

status=0
check() {
	if grep -q -e "$2" "$LOG"; then echo "PASS: $1"; else echo "FAIL: $1"; status=1; fi
}
check "write says it is staged" "^wrote 7 bytes to $P/a.txt (staged: "
check "edit says it is staged" "^replaced 1 occurrence(s) in $P/a.txt (staged: "
check "the agent reads what it wrote" 'edited$'
check "the scratch is not staged" '^wrote 4 bytes to /tmp/veltro/scratch/s.txt$'
if [ "$(cat "$D/a.txt")" = "as it was" ]; then echo "PASS: and the folder's file is as it was"; else echo "FAIL: the folder's file changed"; status=1; fi
[ $status -eq 0 ] && echo "tools9p_staged_test: PASS" || cat "$LOG"
exit $status
