#!/bin/sh
#
# tools9p_live_test.sh — a folder granted live: what an agent writes there
# is in the folder at once, for whoever else has it, and nothing else is
# changed by it (tools9p(8), docs/AGENT-MEMORY.md).
#
# Two tool servers, as two agents have them, on scratch directories of the
# test's own:
#   - write, edit and exec write the folder's own files, saying nothing of
#     staging; what the other agent reads next is that;
#   - write -n (by name: new) makes a file or fails, leaving what is
#     there; of the two agents claiming twenty names at once, one has each;
#   - beside it an rw grant is staged as ever, and one inside a live folder
#     too; a folder granted ro inside a live one refuses every write, a
#     shell's too; one live inside an rw or an ro grant is live;
#   - set to ro it is refused, taken away it is gone;
#   - it is the user's to give: an agent asking for one for an agent of its
#     own is refused, whether or not it holds it; asking for the folder and
#     no more, that one is given it staged;
#   - a home given live has its keyring hidden, as under any grant;
#   - refused: what every agent reads or keeps, a service, a file, the root.
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in tools9p.dis tools/write.dis tools/edit.dis tools/read.dis tools/exec.dis; do
	[ -f "$ROOT/dis/veltro/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

LOG=$(mktemp)
D="$ROOT/usr/livetest.$$"
P="/usr/livetest.$$"
EMUPID=
cleanup() {
	[ -n "$EMUPID" ] && kill "$EMUPID" 2>/dev/null
	rm -rf "$D" "$LOG" "$ROOT/tmp/veltro/cow/3$$-"* "$ROOT/tmp/veltro/scratch/3$$" "$ROOT/tmp/veltro/cow/7$$-"* "$ROOT/tmp/veltro/cow/8$$-"* \
		"$ROOT/tmp/veltro/scratch/7$$" "$ROOT/tmp/veltro/scratch/8$$"
}
trap cleanup EXIT HUP INT TERM
mkdir -p "$D/keyring" "$D/board/draft"
echo secret > "$D/keyring/k"
mkdir -p "$D/board/draft" "$D/board/fixed" "$D/board/claims" "$D/staged/shared" "$D/given/shared"
echo 'as it was' > "$D/board/a.txt"
for f in board/draft board/fixed staged given; do echo 'as it was' > "$D/$f/f"; done

cat > "$D/drive" <<EOF
load std expr
fn call {echo '@@' \$1; echo \$3 > /tool\$2/\$1/ctl; cat /tool\$2/\$1/ctl; echo}
fn grant {g=\$*; echo '@@ grant' \$g; {echo \$g > /mnt/toolctl/ctl} || echo refused}
/dis/veltro/tools9p.dis -a 7$$ -b read,write -p $P/board:live -p $P/board/draft:rw -p $P/board/fixed:ro -p $P/staged:rw -p $P/staged/shared:live -p $P/given:ro -p $P/given/shared:live -p /dis/cp.dis:ro -p /dis/rm.dis:ro read write edit exec
/dis/veltro/tools9p.dis -m /tool.2 -a 8$$ -p $P/board:live read write
sleep 1
cat /tool/paths
echo
call write '' '$P/board/a.txt changed'
call read .2 $P/board/a.txt
call edit '' '$P/board/a.txt changed edited'
call read .2 $P/board/a.txt
call exec '' 'cp $P/staged/f $P/board/sh.txt'
call read .2 $P/board/sh.txt
call write .2 '-n $P/board/a.txt mine'
call write .2 '-n $P/board/new.txt mine'
call write '' '$P/board/draft/f draft'
call write '' '$P/board/fixed/f fixed'
call exec '' 'cp $P/board/a.txt $P/board/fixed/f'
call exec '' 'rm $P/board/fixed/f'
call read '' $P/staged/f
call write '' '$P/staged/f staged'
call write '' '$P/staged/shared/f live1'
call write '' '$P/given/f given'
call write '' '$P/given/shared/f live2'
fn claim {
	for(i in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19) {
		echo '-n $P/board/claims/'^\$i^' agent'^\$2 > /tool\$1/write/ctl
		cat /tool\$1/write/ctl
		echo
	}
}
echo '@@CLAIMS'
{claim '' 1} & one=\$apid
claim .2 2
while {ftest -d /prog/\$one} {sleep 1}
echo '@@CLAIMED'
/dis/veltro/tools9p.dis -m /tool.4 -a 7$$ -p $P:live read
sleep 1
call read .4 $P/keyring/k
call read .4 $P/given/f
echo '@@ delegate'
echo 'tools=read paths=$P/board:live' > /mnt/toolctl/agents/new
echo 'tools=read paths=$P/staged:live' > /mnt/toolctl/agents/new
echo 'provision 3$$ tools=write paths=$P/board' > /mnt/toolctl/ctl
sleep 3
echo '@@ given on'
cat /tool.3$$/paths
echo
call write .3$$ '$P/board/a.txt bychild'
for p in /lib/veltro /LIB /dis /mnt/llm /tmp/veltro/x /tmp / $P/board/a.txt {grant bindpath \$p live}
grant setperm $P/board ro
call write '' '$P/board/a.txt later'
call exec '' 'cp $P/staged/f $P/board/a.txt'
grant setperm $P/board live
call write '' '$P/board/b.txt again'
grant unbindpath $P/board
call write '' '$P/board/c.txt gone'
echo '@@DONE'
EOF
"$EMU" -c1 -r"$ROOT" /dis/sh.dis "$P/drive" </dev/null >"$LOG" 2>&1 &
EMUPID=$!
i=0
while [ $i -lt 60 ] && ! grep -q '@@DONE' "$LOG"; do sleep 0.5; i=$((i + 1)); done
kill "$EMUPID" 2>/dev/null
wait "$EMUPID" 2>/dev/null
EMUPID=

status=0
ok() { if [ "$1" -eq 0 ]; then echo "PASS: $2"; else echo "FAIL: $2"; status=1; fi; }
said() { grep -q -e "$2" "$LOG"; ok $? "$1"; }
holds() { [ "$(cat "$D/$2" 2>/dev/null)" = "$3" ]; ok $? "$1"; }

said "the script ran to its end" '^@@DONE'
said "/tool/paths names it" "^$P/board live\$"
said "write lands, saying nothing of staging" "^wrote 7 bytes to $P/board/a.txt\$"
said "and the other agent reads it" 'changed$'
said "edit too" "^replaced 1 occurrence(s) in $P/board/a.txt\$"
said "and the other reads that" 'edited$'
holds "and a shell's write" board/sh.txt 'as it was'
said "a new file that is there is refused" "^error: $P/board/a.txt is already there: left as it is, nothing written"
holds "and left as it was" board/a.txt edited
holds "one that is not is made" board/new.txt mine
said "an rw folder inside it is staged" "^wrote 5 bytes to $P/board/draft/f (staged: "
holds "and as it was" board/draft/f 'as it was'
said "an ro folder inside it is refused" "^error: $P/board/fixed/f is read-only"
holds "a shell's write and remove too" board/fixed/f 'as it was'
said "an rw folder beside it is staged" "^wrote 6 bytes to $P/staged/f (staged: "
holds "and as it was" staged/f 'as it was'
holds "one live inside an rw folder is live" staged/shared/f live1
holds "one live inside an ro folder is live" given/shared/f live2
holds "and the ro folder as it was" given/f 'as it was'

sed -n '/^@@CLAIMS/,/^@@CLAIMED/p' "$LOG" > "$LOG.c"
# (two agents' lines may run together: counted as words)
won=$(grep -o 'wrote [0-9]' "$LOG.c" | wc -l); lost=$(grep -o 'is already there' "$LOG.c" | wc -l); there=$(ls "$D/board/claims" | wc -l)
rm -f "$LOG.c"
[ "$won" -eq 20 ] && [ "$lost" -eq 20 ] && [ "$there" -eq 20 ]
ok $? "of two agents claiming twenty names at once, one has each ($won made, $lost refused, $there there)"

[ "$(grep -c "denied $P/[a-z]*: a live grant is the user's to give" "$LOG")" -eq 2 ]
ok $? "an agent cannot give a live grant, holding one or not"
said "asked for the folder alone, its agent has it staged" "^$P/board rw\$"
said "and what that one writes is staged" "^wrote 7 bytes to $P/board/a.txt (staged: "
[ "$(grep -c 'cannot be live' "$LOG")" -eq 7 ] && grep -q 'root path is not grantable' "$LOG"
ok $? "the system's trees, a service, a file and the root cannot be live"
said "a home given live shows no keys" "cannot open $P/keyring/k"
! grep -q secret "$LOG"
ok $? "nor what is in them"
said "set to ro it is refused" "^error: $P/board/a.txt is read-only"
holds "by a shell too, and the agent's agent changed nothing" board/a.txt edited
holds "set live again it is written" board/b.txt again
[ ! -e "$D/board/c.txt" ]
ok $? "taken away, it is not"

[ $status -eq 0 ] && echo "tools9p_live_test: PASS" || cat "$LOG"
exit $status
