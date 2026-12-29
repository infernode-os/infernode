#!/bin/bash
#
# tests/host/proto_test.sh
#
# Proto files (proto(6)), written and read: what install/mkproto writes of
# a tree with awkward names in it, install/ckproto, fs(1)'s proto and
# disk/mkfs each read back as that tree (names it quotes were read with the
# quotes in them); a name no proto file can give is said and fails.
# disk/mkfs takes the mode, owner, group and source a line gives (it
# ignored them all) and fs the mode with a letter before it; a mode of a
# letter alone is refused.  fs's proto and alphabet's write the same tree of
# one file: names quoted, *, sources, the root with its own mode.  ckproto, proto2list and disk/ftl fail when they
# fail, disk/ftl for an image it could not write whole too.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/proto.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
chmod 755 "$D"	# what is made in a directory has no more than its mode
mkdir -p "$D/t/dir" "$D/t/empty" "$D/bad" "$D/mem"
echo 1 > "$D/t/dir/two words"; echo 2 > "$D/t/dir/plain"; echo 3 > "$D/t/it's"
echo 4 > "$D/t/#hash"; echo five > "$D/t/zz"
echo 6 > "$D/bad/\$x"; echo 7 > "$D/bad/ok"
printf 'dir d700\n\tplain 600 bob grp\nzz - - - /dir/plain\n' > "$D/fields"
printf 'zz d\n' > "$D/letter"
head -c 100352 /dev/zero > "$D/kfs"
mkdir -p "$D/s/dir/sub" "$D/s/empty"
echo 1 > "$D/s/dir/f"; echo 2 > "$D/s/dir/sub/g"; echo 3 > "$D/s/a b"; echo 4 > "$D/s/h"
chmod 755 "$D/s" "$D/s/empty" "$D/s/dir/sub"; chmod 700 "$D/s/dir"
printf "dir\\td755\\n\\t*\\nempty\\n\\tnew - - - $T/s/h\\n'a b'\\nh\\nlast - - - $T/s/h\\n" > "$D/all"
printf '+\nzzz\n' > "$D/notlast"
cat > "$D/run.sh" <<EOF
load std
cd $T
fn st { n=\${hd \$*}; c=\${tl \$*}; if {\$c >\$n.out >[2] \$n.err} {echo status \$n ok} {echo status \$n failed} }
st mkproto install/mkproto t
st bad install/mkproto bad
st ckproto install/ckproto -r $T/t mkproto.out
st fs fs entries {proto -r $T/t mkproto.out}
st mkfs disk/mkfs -a -s $T/t mkproto.out
st fields disk/mkfs -a -s $T/t fields
st fsmode fs entries {filter {mode go-rx} {proto -r $T/t fields}}
st last fs entries {proto -r $T/s notlast}
st fswrite fs write fsw {proto -r $T/s all}
load alphabet
typeset /fs
type /string /fd /fs/fs /status
import /fs/proto /fs/write
autoconvert string fd /read
-{write {proto -r $T/s $T/all} $T/alw}
st letter disk/mkfs -a -s $T/t letter
st cknone install/ckproto nosuch
st listnone install/proto2list nosuch
st ftl disk/ftl 1048576 65536 kfs ftl.img
st ftlnone disk/ftl 1048576 65536 nosuch f1
memfs -m 300000 $T/mem
st ftlfull disk/ftl 1048576 65536 kfs mem/f2
echo END
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
rc=0
is() { grep -q "^status $1 $2$" "$D/out"; }
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
names="/#hash
/dir
/dir/plain
/dir/two words
/empty
/it's
/zz"
is mkproto ok && is ckproto ok && [ ! -s "$D/ckproto.out" ] && [ ! -s "$D/ckproto.err" ]
check $? "ckproto finds all that mkproto wrote" "$(cat "$D"/ckproto.*)"
got=$(sed "s|^$T/t||" "$D/fs.out" | grep . | LC_ALL=C sort)
[ "$got" = "$names" ] && [ ! -s "$D/fs.err" ]
check $? "so does fs" "$got $(cat "$D/fs.err")"
got=$(grep -a '^/\|^'"'"'/' "$D/mkfs.out" | sed "s/ [0-7]* [^ ]* [^ ]* [0-9]* [0-9]*$//; s/^'\(.*\)'$/\1/; s/''/'/g" | LC_ALL=C sort)
[ "$got" = "$names" ]
check $? "so does mkfs" "$got $(cat "$D/mkfs.err")"
is bad failed && grep -q 'no proto file' "$D/bad.err" && [ "$(cat "$D/bad.out")" = ok ]
check $? "mkproto says a name no proto file can give, and fails" "$(cat "$D"/bad.out "$D"/bad.err)"
grep -aq '^/dir 20000000700 ' "$D/fields.out" && grep -aq '^/dir/plain 600 bob grp ' "$D/fields.out"
check $? "mkfs takes a line's mode, owner and group" "$(cat "$D/fields.out")"
grep -aA1 '^/zz ' "$D/fields.out" | grep -qx 2
check $? "and its source" "$(cat "$D/fields.out")"
grep -q '/dir$' "$D/fsmode.out"
check $? "fs takes a mode with a letter before it" "$(cat "$D"/fsmode.*)"
is last failed && grep -q '/h$' "$D/last.out" && grep -q 'zzz not found' "$D/last.err"
check $? "a last name that is not there is said (it ended fs)" "$(cat "$D"/last.*)"
want="d755 
d755 dir
d755 dir/sub
d755 empty
fa b
fdir/f
fempty/new
fh
flast"
for i in fsw alw; do
	got=$(cd "$D/$i" && find . \( -type d -printf 'd%m %P\n' \) -o -printf 'f%P\n' | LC_ALL=C sort)
	[ "$got" = "$(echo "$want" | LC_ALL=C sort)" ]
	check $? "$i: all that a proto file names is written, directories with their modes" "$got"
done
grep -q 'bad mode' "$D/letter.err" && grep -aq '^/zz ' "$D/letter.out"
check $? "a mode of a letter alone is refused" "$(cat "$D/letter.err")"
is cknone failed && is listnone failed
check $? "ckproto and proto2list fail with no proto file" "$(grep none "$D/out")"
is ftl ok && [ "$(wc -c < "$D/ftl.img")" -eq 1048576 ]
check $? "ftl makes an image" "$(cat "$D/ftl.err")"
is ftlnone failed && is ftlfull failed && grep -q 'error writing' "$D/ftlfull.err"
check $? "and fails with no input, or no room for all of it" "$(grep ftl "$D/out")"
grep -q '^END$' "$D/out"
check $? "every command ended" "$(tail -3 "$D/out")"
[ $rc = 0 ] && echo "PASS: proto_test"
exit $rc
