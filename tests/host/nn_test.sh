#!/bin/bash
#
# tests/host/nn_test.sh
#
# nn(2), a neural network made and trained in Limbo, and the commands
# over it:
#
#   - nn_test and tetrissim_test under -c0 and -c1
#   - nn/fit learns exclusive or from four lines and nn/apply answers
#     them; fit goes on from a net that exists; a line of the wrong
#     length and a net that is none are refused
#   - nn/tetrislearn on a board 6 by 10: after 200 games of its own it
#     clears at least ten times the rows a game it began with, and the
#     interpreter and the JIT print the same lines, game for game
#   - nn/tetrisplay with the net it wrote clears rows, a game for a
#     seed the same twice; the net refused for a board of another size;
#     tetrislearn goes on from the net
#
# Run from project root: ./tests/host/nn_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in nn/fit.dis nn/apply.dis nn/tetrislearn.dis nn/tetrisplay.dis lib/nn.dis lib/tetrissim.dis tests/nn_test.dis tests/tetrissim_test.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done

W="$ROOT/tmp/nn_test.$$"
rm -rf "$W"
mkdir -p "$W"
trap '[ -n "$KEEP" ] || rm -rf "$W"' EXIT
E=/tmp/nn_test.$$

fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails+1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', want '$3'"; fi; }

emu() { with_timeout 300 "$EMU" "$@" 2>&1 | grep -v '^fs: fsqid'; }

for c in 0 1; do
	for t in nn_test tetrissim_test; do
		out=$(emu -c$c -r"$ROOT" /tests/$t.dis)
		if echo "$out" | grep -q '^PASS'; then ok "$t -c$c"; else bad "$t -c$c"; echo "$out" | tail -20; fi
	done
done

printf '# exclusive or\n0 0 0\n0 1 1\n\n1 0 1\n1 1 0\n' > "$W/xor"
printf '0 0\n1 0\n0 1 1\n1 1 0\n' > "$W/ask"
printf '0 0 0\n0 1\n' > "$W/short"
echo 'not a net' > "$W/junk.nn"
cat > "$W/fit.sh" <<RUN
load std
nn/fit -l '2 8 1' -o sigmoid -n 2000 -r 0.01 $E/xor.nn $E/xor > $E/fit.out; echo FIT-\$status
nn/apply $E/xor.nn $E/ask > $E/apply.out; echo APPLY-\$status
nn/fit -n 3 $E/xor.nn $E/xor > $E/fit2.out; echo AGAIN-\$status
nn/fit -n 3 $E/xor.nn $E/short >[2] /dev/null; echo SHORT-\$status
nn/fit -n 3 $E/none.nn $E/xor >[2] /dev/null; echo NONET-\$status
nn/apply $E/junk.nn $E/ask >[2] /dev/null; echo JUNK-\$status
nn/fit -l '2 8 1' -a wavy $E/w.nn $E/xor >[2] /dev/null; echo ACT-\$status
RUN
out=$(emu -c1 -r"$ROOT" sh $E/fit.sh)
check "fit exits clean" "$(echo "$out" | grep -c '^FIT-$')" 1
check "apply exits clean" "$(echo "$out" | grep -c '^APPLY-$')" 1
check "fit prints a line a pass" "$(wc -l < "$W/fit.out" | tr -d ' ')" 2000
check "exclusive or learned" "$(awk 'END { print ($2 < 0.01) }' "$W/fit.out")" 1
check "apply answers each line" "$(awk '{ printf "%d", ($1 > 0.5) } END { print "" }' "$W/apply.out")" 0110
check "fit goes on from a net" "$(echo "$out" | grep -c '^AGAIN-$')" 1
check "and from where it was" "$(awk 'NR == 1 { print ($2 < 0.01) }' "$W/fit2.out")" 1
check "a short line refused" "$(echo "$out" | grep -c '^SHORT-.')" 1
check "no net and no layers refused" "$(echo "$out" | grep -c '^NONET-.')" 1
check "a file that is no net refused" "$(echo "$out" | grep -c '^JUNK-.')" 1
check "an unknown activation refused" "$(echo "$out" | grep -c '^ACT-.')" 1

# learning: 200 games on a small board
emu -c1 -r"$ROOT" /dis/nn/tetrislearn.dis -W 6 -H 10 -g 200 $E/t.nn > "$W/learn1"
first=$(awk '$1 == 20 { print $2 }' "$W/learn1")
last=$(awk '$1 == 200 { print $2 }' "$W/learn1")
echo "     rows a game: $first in the first 20 games, $last in games 181-200"
check "it began knowing nothing" "$(awk -v f="$first" 'BEGIN { print (f < 1.5) }')" 1
check "and learned" "$(awk -v f="$first" -v l="$last" 'BEGIN { print (l >= 10 && l >= 10*f) }')" 1
[ -s "$W/t.nn" ] && ok "the net written" || bad "no net written"

# the same learning interpreted, game for game (all but the seconds)
emu -c0 -r"$ROOT" /dis/nn/tetrislearn.dis -W 6 -H 10 -g 160 $E/t0.nn | awk '{ $NF = ""; print }' > "$W/learn0"
head -9 "$W/learn1" | awk '{ $NF = ""; print }' > "$W/learn1.head"
if cmp -s "$W/learn0" "$W/learn1.head"; then ok "-c0 and -c1 learn alike"; else bad "-c0 and -c1 differ"; diff "$W/learn0" "$W/learn1.head" | head; fi

cat > "$W/play.sh" <<RUN
load std
nn/tetrisplay -q -W 6 -H 10 -n 10 -s 7 $E/t.nn > $E/play.a; echo PLAY-\$status
nn/tetrisplay -q -W 6 -H 10 -n 10 -s 7 $E/t.nn > $E/play.b
nn/tetrisplay -W 6 -H 10 -m 3 $E/t.nn > $E/play.text
nn/tetrisplay -q $E/t.nn >[2] /dev/null; echo SIZE-\$status
nn/tetrislearn -W 6 -H 10 -g 40 $E/t.nn > $E/learn2; echo MORE-\$status
nn/tetrislearn -g 1 $E/t.nn >[2] /dev/null; echo LSIZE-\$status
RUN
out=$(emu -c1 -r"$ROOT" sh $E/play.sh)
check "play exits clean" "$(echo "$out" | grep -c '^PLAY-$')" 1
check "ten games played" "$(wc -l < "$W/play.a" | tr -d ' ')" 10
rows=$(awk '{ s += $1 } END { print s/NR }' "$W/play.a")
echo "     tetrisplay: $rows rows a game"
check "the net plays" "$(awk -v r="$rows" 'BEGIN { print (r >= 5) }')" 1
if cmp -s "$W/play.a" "$W/play.b"; then ok "a seed's games the same twice"; else bad "a seed's games differ"; fi
check "boards printed" "$(grep -c '^[.#][.#][.#][.#][.#][.#]$' "$W/play.text")" 30
check "a net for another board refused by play" "$(echo "$out" | grep -c '^SIZE-.')" 1
check "and by learn" "$(echo "$out" | grep -c '^LSIZE-.')" 1
check "learning goes on from the net" "$(echo "$out" | grep -c '^MORE-$')" 1
check "and from what it knew" "$(awk '$1 == 20 { print ($2 >= 3) }' "$W/learn2")" 1

if [ $fails -eq 0 ]; then
	echo "PASS"
	exit 0
fi
echo "FAIL: $fails"
exit 1
