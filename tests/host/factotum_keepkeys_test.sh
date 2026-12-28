#!/bin/bash
#
# tests/host/factotum_keepkeys_test.sh
#
# auth/factotum -f does not lose the keys already in its key file.  With
# little room on the disk a save removed the old file, could not write the
# new one, and removed its copy of that too; and a file that could not be
# read at the start was said nothing about, and the first key added was
# saved over it.  A save stopped between its two steps is finished at the
# next start.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/keepkeys.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
# run name: the commands on standard input, in an emulator of their own
run() {
	{ echo 'load std'; echo "cd $T"; cat; echo "echo halt > '#c/sysctl'"; } > "$D/$1.sh"
	SDL_VIDEODRIVER=dummy with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/$1.sh" < /dev/null > "$D/$1.out" 2>&1
}
F="auth/factotum -p testpassword123 -f $T"
add() { echo "echo 'key proto=pass service=$1 user=v !password=$2' > /mnt/factotum/ctl"; }
sync='if {echo sync > /mnt/factotum/ctl} {echo sync ok} {echo sync failed}'

run make <<E2
$F/good
$(add old x)
$sync
E2
[ -s "$D/good" ] && grep -q '^sync ok' "$D/make.out"; check $? "a key saved" "$(tail -2 "$D/make.out")"

big=$(printf '%01500d' 0)
for m in 2000 3000 4000; do
	mkdir "$D/d$m"
	run "small$m" <<E2
memfs -m $m $T/d$m
cp good d$m/k
$F/d$m/k
$(add new "$big")
$sync
cp d$m/k left$m
E2
	run "read$m" <<E2
$F/left$m
cat /mnt/factotum/ctl
E2
	grep -q 'service=old' "$D/read$m.out"; check $? "$m bytes of disk: the key there before is still there" "$(tail -2 "$D/small$m.out")"
done

head -c 20 "$D/good" > "$D/cut"; cp "$D/cut" "$D/cut.was"
run cut <<E2
$F/cut
$(add new y)
$sync
cat /mnt/factotum/ctl
cat /mnt/factotum/secstore
E2
cmp -s "$D/cut" "$D/cut.was"; check $? "a key file that cannot be read is not written over" "$(ls -l "$D/cut")"
grep -q '^factotum: keyfile: .*nothing will be saved' "$D/cut.out"; check $? "it is said when factotum starts" "$(head -3 "$D/cut.out")"
grep -q '^sync failed' "$D/cut.out" && grep -q '^notsaving ' "$D/cut.out"; check $? "a sync fails, and the secstore file says why" "$(tail -3 "$D/cut.out")"
grep -q 'service=new' "$D/cut.out"; check $? "factotum serves the keys it is given" "$(tail -3 "$D/cut.out")"

cp "$D/good" "$D/part.tmp"
run part <<E2
$F/part
cat /mnt/factotum/ctl
E2
grep -q 'service=old' "$D/part.out" && cmp -s "$D/part" "$D/good" && [ ! -e "$D/part.tmp" ]; check $? "a save stopped before its rename is finished" "$(tail -2 "$D/part.out")"

run fresh <<E2
$F/fresh
$(add first z)
$sync
E2
[ -s "$D/fresh" ] && grep -q '^sync ok' "$D/fresh.out" && ! grep -q '^factotum:' "$D/fresh.out"; check $? "a new key file is made" "$(tail -2 "$D/fresh.out")"
[ $rc = 0 ] && echo "PASS: factotum_keepkeys_test"
exit $rc
