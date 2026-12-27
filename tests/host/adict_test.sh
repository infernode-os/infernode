#!/bin/sh
#
# adict_test.sh — adict, dict(7)'s windows in Acme, clicked in: a match
# chosen from the list by its number is the one opened (it was the one
# after), and Next at the last entry leaves the window on it, with Prev
# going back from there (it was left on nothing, for good).  Acme runs
# the script from a dump file, as only its own commands see its files.
# Acme's own commands come before /dis, and on a disk that takes dict
# for Dict (macOS's, Windows's) Acme's Dict was run for dict(1): nothing
# was ever found.  So it is given a dict.dis that is its Dict, here too.
# Runs on a headless emulator: its in-memory screen (-g) is enough.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/acme.dis dis/dict.dis dis/dict/adict.dis acme/dis/Dict.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/adict_test.$$
mkdir -p "$ROOT/$T/dict"
LOG="$ROOT/$T/log"
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"

printf 'a\tone\nb1\ttwo\nb2\tthree\nc\tlast\n' > "$T/dict/simple"
printf 'a\t0\nb1\t6\nb2\t13\nc\t22\n' > "$T/dict/simpleindex"
cp -R acme/dis "$T/acmedis"
rm -f "$T/acmedis/Dict.dis"
cp acme/dis/Dict.dis "$T/acmedis/dict.dis"
{
	printf '/\n\n\n%11d \n' 0
	printf 'e%11d %11d %11d %11d %11d \n' 0 0 0 0 0
	printf '\n/\nsh /%s/run\n' "$T"
} > "$T/dump"
echo "sh /$T/drive >'#c/cons' >[2=1]; echo halt >'#c/sysctl'" > "$T/run"
cat > "$T/drive" <<EOF2
load std
bind /$T/dict /lib/dict
# x y button
fn click {
	echo m \$1 \$2 0 > /dev/pointer; sleep 1
	echo m \$1 \$2 \$3 > /dev/pointer; sleep 1
	echo m \$1 \$2 0 > /dev/pointer; sleep 2
}
fn show {w=\$2; echo R \$1 \`{sed 1q /mnt/acme/\$w/body}}
{dict/adict -d simple c}&
sleep 3
show shown 1
# Next, then Prev, in the tag
click 295 47 2
show next 1
click 260 47 2
show prev 1
echo del > /mnt/acme/1/ctl
{dict/adict -d simple 'b.*'}&
sleep 3
# the 1 of the first match
click 23 64 4
show match 3
echo R done
EOF2
with_timeout 90 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x700 -r"$ROOT" \
	/dis/sh.dis -c "bind /$T/acmedis /acme/dis; wm/wm acme -c 1 -l /$T/dump" </dev/null >"$LOG" 2>&1 || true

failed=0
check() {	# what line
	if grep -qx "R $2" "$LOG"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"
		failed=1
	fi
}
check "the word asked for is shown" "shown c last"
check "Next at the last entry stays there" "next c last"
check "Prev goes back from it" "prev b2 three"
check "the match numbered 1 is the first" "match b1 two"
check "the drive finished" "done"
[ $failed = 0 ] || { cat "$LOG"; exit 1; }
echo "PASS"
