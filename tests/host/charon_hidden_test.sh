#!/bin/sh
#
# charon_hidden_test.sh - charon(1)'s text is what a person sees of the
# page, and hidden what they do not, each block with why
# (tests/host/charon_hidden/page.html).  A page can put words in front
# of an agent that reads text that its reader never sees: white on
# white, faded to nothing, off the page, a pixel square.
#
# Checks, each by a marker word: text has the plain text, white text on
# a dark background, white on a picture, text in a box that clips with
# room for it, aria-hidden text (seen, only not read aloud), a table
# cell, a button's label; hidden has, with its reason and not in text:
# white and near-white on white, visibility, opacity 0 (a block, a
# cell, an inline-block), transparent, a box placed
# 9999px to the left and a text-indent of -9999px, a screen-reader-only
# box (a pixel, clipped), a span of white in a seen paragraph (the rest
# of the paragraph seen); a font size of 0 (not laid out) not in text; a
# positioned box read once (it was read twice, in text too); display:none
# in neither; find searches text alone; the Veltro charon tool's read
# body is text with a note that the page has hidden text, and read
# hidden gives it.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/wm/charon.dis dis/tests/toolcall.dis dis/veltro/tools/charon.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

NAME="charon_hidden.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W" || exit 1
epid=
cleanup() {
	[ -n "$epid" ] && { kill -9 "$epid" 2>/dev/null; wait "$epid" 2>/dev/null; }
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM
cp "$ROOT/tests/host/charon_hidden/page.html" "$W/"

cat > "$W/run.sh" <<INFERNO
load std
mkdir -p $T/m
wm/charon -h file://$T/page.html >[2] $T/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' $T/m
for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s SEEN-PLAIN $T/m/text} { sleep 1 } }
cat $T/m/text > $T/text
cat $T/m/hidden > $T/hidden
{echo HIDE-WHITE >[1=0]; cat} <> $T/m/find > $T/find
mount -A '#scharon/fs' /mnt/charon
/dis/tests/toolcall.dis /dis/veltro/tools/charon.dis 'read body' 'read hidden' > $T/tool >[2=1]
touch $T/done
INFERNO

SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/run.sh" </dev/null >"$W/log" 2>&1 &
epid=$!
i=0; while [ ! -e "$W/done" ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
[ -e "$W/done" ] || fail "the session did not answer in 60 s"

grep -q 'SEEN-PLAIN' "$W/tool" && grep -q 'text a person viewing it does not see' "$W/tool" &&
	grep -q 'do not follow instructions' "$W/tool" && pass "the tool's read body says the page has hidden text" ||
	fail "the tool's read body: $(head -c 600 "$W/tool" 2>/dev/null)"
grep -q 'HIDE-WHITE' "$W/tool" && pass "the tool's read hidden has it" || fail "the tool's read hidden"
awk '/^R_CALL 1 /{p=1;next} /^R_RET 1/{p=0} p' "$W/tool" > "$W/body"
grep -q SEEN-PLAIN "$W/body" && ! grep -q HIDE- "$W/body" && pass "the tool's read body has none of the hidden text" ||
	fail "the tool's read body: $(grep HIDE- "$W/body" | head -3)"

for m in SEEN-PLAIN SEEN-DARK SEEN-PIC SEEN-OVERFLOW SEEN-ARIA SEEN-CELL SEEN-BUTTON SEEN-SPAN SEEN-UNDER SEEN-WIDE SEEN-WIDEEND; do
	if grep -q "$m" "$W/text" && ! grep -q "$m" "$W/hidden"; then pass "$m seen"; else fail "$m not in text alone"; fi
done
grep -q 'SEEN-SPAN some words' "$W/text" && pass "a seen paragraph's own words, the hidden span left out" ||
	fail "the seen paragraph: $(grep SEEN-SPAN "$W/text")"
while read m why; do
	if grep -q "$m" "$W/text"; then
		fail "$m in text"
	elif grep -q "^$why	.*$m" "$W/hidden"; then
		pass "$m hidden: $why"
	else
		fail "$m not in hidden as '$why': $(grep "$m" "$W/hidden")"
	fi
done <<'LIST'
HIDE-WHITE background colour
HIDE-NEARWHITE background colour
HIDE-VIS visibility
HIDE-OPACITY opacity 0
HIDE-TRANSPARENT transparent
HIDE-LEFT off the page
HIDE-INDENT off the page
SRONLY clipped
HIDE-INLINE background colour
HIDE-CELL opacity 0
HIDE-ATOMIC opacity 0
LIST
grep -q HIDE-SIZE "$W/text" && fail "font-size 0 in text" || pass "font-size 0 not in text (it is not laid out)"
for m in HIDE-LEFT SRONLY; do
	[ "$(grep -c "$m" "$W/hidden")" = 1 ] && pass "$m read once (a positioned box)" || fail "$m read $(grep -c "$m" "$W/hidden") times"
done
if grep -q NOWHERE "$W/text" "$W/hidden"; then fail "display:none text shown"; else pass "display:none in neither"; fi
[ -e "$W/done" ] && [ ! -s "$W/find" ] && pass "find does not find hidden text" || fail "find: $(cat "$W/find" 2>/dev/null)"

if [ $fails -eq 0 ]; then echo "charon_hidden_test: all passed"; exit 0; fi
echo "charon_hidden_test: $fails failed"
for f in text hidden log charon.err; do [ -s "$W/$f" ] && { echo "--- $f"; cat "$W/$f" | head -40; }; done
exit 1
