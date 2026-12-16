#!/bin/sh
#
# charon_hostile_test.sh - Charon's files (charon(1), charonfs) against
# a page written to mislead whoever reads them, and a writer whose
# command is longer than a 9P message.  An agent reads links and forms
# a line at a time and sets fields with text it was given: a line the
# page forges is a control or link that is not there, and the tail of
# a long value run as a command goes where the page's author likes.
#
# Checks: forms has a line for each control and no more, whatever the
# controls are named (a name with a newline was a line of its own);
# names, option values and link URLs are each one word; a set longer
# than a message is refused whole, with the text that would have been
# its second message an "open" (it was run: the session went there);
# a set of 7900 bytes sets its value; a view of 100000 pixels a side is
# refused and the session answers after.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/wm/charon.dis" ] || { echo "SKIP: dis/wm/charon.dis not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

NAME="charon_hostile.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W" || exit 1
epid=
cleanup() {
	[ -n "$epid" ] && { kill -9 "$epid" 2>/dev/null; wait "$epid" 2>/dev/null; }
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM

cp "$ROOT/tests/host/charon_hostile/page.html" "$ROOT/tests/host/charon_hostile/two.html" "$W/"

cat > "$W/run.sh" <<INFERNO
load std
mkdir -p $T/m
wm/charon -h file://$T/page.html >[2] $T/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' $T/m
for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s long $T/m/forms} { sleep 1 } }
cat $T/m/forms > $T/forms
cat $T/m/links > $T/links
cat $T/m/title > $T/title
cat $T/m/console > $T/console
touch $T/read-done
while {! ftest -e $T/cmds-ready} {sleep 1}
node=\`{cat $T/node}
for c in cut ok {
	cat $T/cmd.\$c > $T/m/ctl >[2] $T/err.\$c
	sleep 2
	cat $T/m/title > $T/title.\$c
	grep ' text long ' $T/m/forms > $T/long.\$c
}
echo size 100000x100000 > $T/m/ctl >[2] $T/err.size
echo width 100000 > $T/m/ctl >[2] $T/err.width
cat $T/m/title > $T/title.size
touch $T/done
INFERNO

SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/run.sh" </dev/null >"$W/log" 2>&1 &
epid=$!
waitfor() { i=0; while [ ! -e "$W/$1" ] && [ $i -lt "$2" ]; do sleep 1; i=$((i+1)); done; [ -e "$W/$1" ]; }

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }

waitfor read-done 60 || { fail "the page's files were not read"; tail -20 "$W/log" "$W/charon.err" 2>/dev/null; exit 1; }

# the page has five controls and two links
n=$(grep -vc "^	" "$W/forms")
[ "$n" = 5 ] && pass "forms has a line for each of the page's five controls and no other" || fail "forms has $n control lines: $(cat "$W/forms")"
grep -q "^1 9[0-9] " "$W/forms" "$W/console" "$W/links" && fail "a forged line: $(grep "^1 9[0-9] " "$W/forms" "$W/console" "$W/links")" || pass "no line the page forged, in forms, links or console"
awk '!/^\t/ && NF < 4 {bad=1} !/^\t/ && $3 !~ /^(text|select|submit)$/ {bad=1} END {exit bad}' "$W/forms" &&
	grep -q " text two%20words w" "$W/forms" && pass "a control's name is one word (two%20words)" || fail "names: $(cat "$W/forms")"
grep -q "^	option a%20b%0A1%2097%20text%20opt%20y " "$W/forms" && pass "an option's value is one word" || fail "option: $(grep option "$W/forms")"
[ "$(wc -l < "$W/links")" = 2 ] && awk '$2 ~ /^http:\/\/h\.test\/a%20bc$/ && $3 == "Home" {ok=1} END {exit !ok}' "$W/links" &&
	pass "a link is one line and its URL one word" || fail "links: $(cat "$W/links")"
[ "$(wc -l < "$W/title")" = 1 ] && pass "the title is one line" || fail "title: $(cat "$W/title")"

node=$(awk '$4=="long" {print $2}' "$W/forms")
echo "$node" > "$W/node"
# A set whose text from byte 8192 on is "open file://.../two.html": what
# a second 9P message of it would hold.  And one that fits.
python3 -I - "$W" "$node" "$T" <<'PY'
import sys
w, node, t = sys.argv[1:]
head = ("set %s " % node).encode()
tail = ("open file://%s/two.html" % t).encode()
open(w + "/cmd.cut", "wb").write(head + b"x" * (8192 - len(head)) + tail)
open(w + "/cmd.ok", "wb").write(head + b"y" * 7900)
PY
touch "$W/cmds-ready"
waitfor done 60 || { fail "the commands did not finish"; tail -20 "$W/log"; }

t=$(cat "$W/title.cut" 2>/dev/null)
[ "$t" != PWNED ] && [ -n "$t" ] && pass "a set longer than a message: its tail is not run as a command (title $t)" || fail "the tail of a long set was run: title '$t'"
[ -s "$W/err.cut" ] && ! grep -q "xxxxxxxx" "$W/long.cut" && pass "and it is refused whole: $(head -c 80 "$W/err.cut")" || fail "the long set: err '$(cat "$W/err.cut")', value $(wc -c < "$W/long.cut") bytes"
[ "$(awk '{print length($5)}' "$W/long.ok")" = 7900 ] && [ ! -s "$W/err.ok" ] && pass "a set of 7900 bytes sets the value" || fail "7900-byte set: $(wc -c < "$W/long.ok") bytes, err '$(cat "$W/err.ok")'"
[ -s "$W/err.size" ] && [ -s "$W/err.width" ] && [ -s "$W/title.size" ] && pass "a view of 100000 pixels a side is refused, and the session answers" || fail "size: '$(cat "$W/err.size")' width: '$(cat "$W/err.width")'"

[ $fails -eq 0 ] && { echo "charon_hostile_test: all passed"; exit 0; }
echo "charon_hostile_test: $fails failed"
for f in log charon.err; do [ -s "$W/$f" ] && { echo "--- $f"; tail -15 "$W/$f"; }; done
exit 1
