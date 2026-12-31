#!/bin/bash
#
# tests/host/mkfs_error_test.sh
#
# disk/mkfs and disk/mkext when something cannot be copied.  mkfs put what it
# had read of a file whose read failed in the place of the copy already
# there, and both reported success whatever they had left out.  The files
# they can copy are still copied, and what is already there stays.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/mkfse.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
mkdir "$D/s" "$D/s/chan" "$D/r" "$D/x" "$D/y"
echo one > "$D/s/a"; echo two > "$D/s/b"
printf 'a\nb\n' > "$D/whole"
# the file named is the source's; bad's read fails after its first bytes
printf 'a\nbad - - - /chan/bad\nb\n' > "$D/broken"
printf 'a\nnone\nb\n' > "$D/missing"
awk 'BEGIN { for(i = 0; i < 9000; i++) print "line", i }' > "$D/s/big"
printf 'a\nbig\nb\n' > "$D/large"
cat > "$D/run.sh" <<E2
load std file2chan
cd $T
bind -b '#s' /chan
file2chan /chan/bad {if {~ \${rget offset} 0} {rread 'part of '} {rerror 'bad block'}} {} {}
bind /chan s/chan
fn st {n=\$1; if {sh -c \$2 >[2] err.\$n > out.\$n} {echo \$n ok} {echo \$n failed}}
st whole 'disk/mkfs -d x -s s whole'
st broken 'disk/mkfs -d r -s s broken'
st missing 'disk/mkfs -d y -s s missing'
st arch 'disk/mkfs -a -s s large'
st archbroken 'disk/mkfs -a -s s broken'
mkdir e small
st ext 'disk/mkext -d e < out.arch'
memfs -m 30000 $T/small
st small 'disk/mkext -d small < out.arch'
echo finished
echo halt > '#c/sysctl'
E2
SDL_VIDEODRIVER=dummy with_timeout 40 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" < /dev/null > "$D/log" 2>&1
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
has() { grep -q "^$1\$" "$D/log"; }
has 'whole ok' && cmp -s "$D/s/a" "$D/x/a" && cmp -s "$D/s/b" "$D/x/b"
check $? "mkfs of files that can be read" "$(cat "$D/err.whole")"
[ ! -e "$D/r/__mkfstmp" ]; check $? "nor is it left beside it" "$(ls "$D/r")"
[ ! -e "$D/r/bad" ]; check $? "part of a file is not put under its name" "$(cat "$D/r/bad" 2>&1)"
cmp -s "$D/s/b" "$D/r/b"; check $? "the files after it are copied" "$(ls "$D/r")"
for t in broken missing archbroken small; do
	has "$t failed" && [ -s "$D/err.$t" ]; check $? "$t: a failure" "$(cat "$D/err.$t")"
done
cmp -s "$D/s/b" "$D/y/b"; check $? "the files after a missing one are copied" "$(ls "$D/y")"
has 'arch ok' && has 'ext ok' && cmp -s "$D/s/big" "$D/e/big"; check $? "an archive made and extracted" "$(cat "$D/err.ext")"
has finished; check $? "every command ended" "$(tail -3 "$D/log")"
[ $rc = 0 ] && echo "PASS: mkfs_error_test"
exit $rc
