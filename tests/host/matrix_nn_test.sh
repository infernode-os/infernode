#!/bin/bash
#
# tests/host/matrix_nn_test.sh
#
# Matrix's services over nn(2), in a headless Matrix (wm/matrix -h):
# take, nn-fit and nn-loss, each given what it is to do by the words
# after its mount.
#
#   - take copies the files named from its mount into Matrix's data
#   - nn-fit fits a network to take's examples: the same network, byte
#     for byte, that nn/fit makes from the same examples and settings
#   - nn-loss judges take's other examples with it: the lines nn/loss
#     prints; its status the mean and the greatest, with its name
#   - an example file changed outside is taken again and judged again
#   - each service confined to its mount and its own directory: none
#     writes beside its outputs, and the data taken from is unchanged
#   - a service whose words are not what it takes does not start, and
#     says why
#
# Run from project root: ./tests/host/matrix_nn_test.sh
#

set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/matrix.dis dis/matrix/take.dis dis/matrix/nn-fit.dis dis/matrix/nn-loss.dis dis/nn/fit.dis dis/nn/loss.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

H=$(mktemp -d)
trap 'rm -rf "$H"' EXIT
mkdir -p "$H/tmp/data"
printf '0 0 0 # a\n0 1 1 # b\n1 0 1 # c\n1 1 0 # d\n' > "$H/tmp/data/fit.ex"
printf '0 0 0 # usual\n1 1 1 # odd one\n' > "$H/tmp/data/new.ex"
echo secret > "$H/tmp/data/other"
cat > "$H/tmp/comp" <<'COMP'
# learn from fit.ex and say how far new.ex is from it
service take /tmp/data fit.ex new.ex
service nn-fit /tmp/matrix in=take/fit.ex layers=2,8,1 out=sigmoid epochs=2000 rate=0.01 every=1
service nn-loss /tmp/matrix net=nn-fit/net.nn in=take/new.ex every=1
COMP
printf 'service nn-fit /tmp/matrix layers=2,8,1\n' > "$H/tmp/bad1"
printf 'service nn-fit /tmp/matrix in=take/fit.ex layers=2,8,1 colour=red\n' > "$H/tmp/bad2"
printf 'service take /tmp/data\n' > "$H/tmp/bad3"

cat > "$H/tmp/drv.sh" <<'DRV'
load std
path=(/dis/cmd /dis .)
wm/matrix -h /tmp/comp >[2] /tmp/matrix.err &
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 {
	if {ftest -f /tmp/matrix/nn-loss/loss} {} {sleep 1}
}
sleep 2
echo '== TAKEN'; ls /tmp/matrix/take
echo '== FITSTATUS'; cat /tmp/matrix/nn-fit/status
echo '== LOSSSTATUS'; cat /tmp/matrix/nn-loss/status
echo '== LOSS'; cat /tmp/matrix/nn-loss/loss
echo '== BYHAND'
nn/fit -l '2 8 1' -o sigmoid -n 2000 -r 0.01 /tmp/hand.nn /tmp/data/fit.ex > /tmp/hand.fit
cmp /tmp/hand.nn /tmp/matrix/nn-fit/net.nn && echo same-net
cmp /tmp/hand.fit /tmp/matrix/nn-fit/loss && echo same-losses
nn/loss /tmp/hand.nn /tmp/data/new.ex > /tmp/hand.loss
cmp /tmp/hand.loss /tmp/matrix/nn-loss/loss && echo same-judgement
echo '== PARAMS'; cat /tmp/matrix/nn-fit/params; cat /tmp/matrix/take/params
echo '== CHANGE'
echo '0 1 1 # now usual' > /tmp/data/new.ex
sleep 6
cat /tmp/matrix/nn-loss/loss
cat /tmp/matrix/nn-loss/status
echo '== BESIDE'; ls /tmp/matrix/take /tmp/matrix/nn-fit /tmp/matrix/nn-loss; ls /tmp/data
for b in bad1 bad2 bad3 {
	echo '== '^$b
	cat /tmp/$b > /mnt/matrix/composition
	sleep 2
	tail -1 /tmp/matrix.err
}
echo '== DONE'
echo halt > /dev/sysctl
DRV

LOG=$H/log
with_timeout 150 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "bind -c '#U*$H/tmp' /tmp; run /tmp/drv.sh" </dev/null >"$LOG" 2>&1 || true
grep -q '^== DONE' "$LOG" || { echo "FAIL: the driver did not finish"; tail -30 "$LOG"; cat "$H/tmp/matrix.err" 2>/dev/null | tail; exit 1; }

sec() {
	sed -n "/^== $1\$/,/^== /p" "$LOG" | sed '1d;/^== /d'
}
FAILED=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }
has() {	# description, section, pattern
	if sec "$2" | grep -q "$3"; then pass "$1"; else fail "$1 ($2: $(sec "$2" | head -4 | cut -c1-150 | tr '\n' ' '))"; fi
}
hasnot() {
	if sec "$2" | grep -q "$3"; then fail "$1 ($2: $(sec "$2" | head -4 | cut -c1-150 | tr '\n' ' '))"; else pass "$1"; fi
}

has "take copies the files named" TAKEN 'fit.ex'
has "both of them" TAKEN 'new.ex'
hasnot "and no file it was not given" TAKEN 'other'
has "nn-fit says what it fitted" FITSTATUS '^fitted 4 examples 2000 passes loss '
has "its network is nn/fit's, byte for byte" BYHAND '^same-net$'
has "and its losses nn/fit's lines" BYHAND '^same-losses$'
has "nn-loss's lines are nn/loss's" BYHAND '^same-judgement$'
has "an example's name stays with its loss" LOSS '# odd one$'
has "its status names the example furthest out" LOSSSTATUS '^judged 2 examples mean .* greatest .* odd one$'
has "a service's words are its params file" PARAMS '^in=take/fit.ex layers=2,8,1 out=sigmoid epochs=2000 rate=0.01 every=1$'
has "take's too" PARAMS '^fit.ex new.ex$'
has "an example file changed outside is judged again" CHANGE '# now usual$'
has "and the status follows" CHANGE '^judged 1 examples '
hasnot "no temporary file left beside the outputs" BESIDE '\.new$'
[ "$(cat "$H/tmp/data/fit.ex" | wc -l | tr -d ' ')" = 4 ] && [ "$(cat "$H/tmp/data/other")" = secret ] && pass "the data taken from is as it was" || fail "the data directory changed"
has "nn-fit with no in= does not start, saying so" bad1 'init nn-fit: in=file needed'
has "nor with a word it does not take" bad2 'init nn-fit: unknown parameter colour'
has "nor take with no files" bad3 'init take: name the files'

if [ "$FAILED" -ne 0 ]; then
	cat "$LOG"; cat "$H/tmp/matrix.err" 2>/dev/null | tail -20
	echo "matrix_nn_test: $FAILED failed"
	exit 1
fi
echo "matrix_nn_test: PASS"
