#!/bin/bash
#
# tests/host/cmd_status_test.sh
#
# Commands given a file that is not there, beside one that is, say so, do
# the one that is, and fail: ls, wc, strings, freq, cut, disdep, puttar.
# tail and uudecode, which stop at it, fail, and tail when called
# wrongly.  Each said it was not there and succeeded, so a script went on as
# though it had been read (puttar's archive short of a file).  Each still
# succeeds when nothing is wrong.  And freq's table of a second file is
# that file's: it had the first's counts in it too; and freq -r counts
# every rune: one past U+3FFF was left out, one past U+FFFF ended it.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/status.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
echo 'one line of text' > "$D/f"
printf 'begin 644 f.out\n#86)C\n`\nend\n' > "$D/uu"
printf aab > "$D/f1"; printf b > "$D/f2"
printf 'a\xe4\xb8\xad\xf0\x9f\x98\x80\xe4\xb8\xad' > "$D/f3"
cat > "$D/run.sh" <<EOF
load std
cd $T
fn st { n=\$1; shift=\${tl \$*}; if {\$shift >\$n.out >[2] \$n.err} {echo \$n ok} {echo \$n failed} }
fn both {
	c=\$1; good=\${tl \$*}
	st \$c.good \$good
	st \$c.bad \$good nosuch
}
both ls ls f
both wc wc f
both strings strings f
both freq freq f
both cut cut -c1-3 f
both disdep disdep /dis/ls.dis
both puttar puttar f
st tail.good tail f
st tail.bad tail nosuch
st tail.usage tail -n
st uudecode.good uudecode -p uu
st uudecode.bad uudecode -p nosuch
freq -c f1 f2 > two
freq -rx f3 > runes
echo END
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
rc=0
fail() { echo "FAIL: $1"; rc=1; }
for c in ls wc strings freq cut disdep puttar tail uudecode; do
	grep -q "^$c.good ok$" "$D/out" && [ -s "$D/$c.good.out" ] || { fail "$c of a file that is there: $(cat "$D/$c.good.err")"; continue; }
	if grep -q "^$c.bad failed$" "$D/out" && [ -s "$D/$c.bad.err" ]; then
		echo "PASS: $c fails for a file that is not there"
	else
		fail "$c succeeded for a file that is not there: $(cat "$D/$c.bad.err")"
	fi
	case $c in
	tail|uudecode) ;;
	*) [ -s "$D/$c.bad.out" ] || fail "$c did not do the file beside it" ;;
	esac
done
grep -q "^tail.usage failed$" "$D/out" && echo "PASS: tail fails when called wrongly" || fail "tail -n with no number succeeded"
if [ "$(tr -s ' ' < "$D/two" | tr '\n' ';')" = "a 2;b 1;;b 1;;" ] || [ "$(tr -s ' ' < "$D/two" | tr '\n' ';')" = "a 2;b 1;b 1;" ]; then
	echo "PASS: freq counts each file apart"
else
	fail "freq of aab and b: $(tr '\n' ';' < "$D/two")"
fi
if [ "$(tr -s ' ' < "$D/runes" | tr '\n' ';')" = "61 1;4e2d 2;1f600 1;" ]; then
	echo "PASS: freq -r counts every rune"
else
	fail "freq -r: $(tr '\n' ';' < "$D/runes")"
fi
grep -q '^END$' "$D/out" || { fail "the script did not finish"; cat "$D/out"; }
exit $rc
