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
#   - nn/avg: the mean of two nets weight by weight, nets of two shapes
#     and a file that is none refused; nothing left beside a net written
#   - a grid in one emulator: tetrislearn -g 0 makes its net, two nodes
#     (-j) begin from it, write theirs to nodes/, take up the mean that
#     a loop of nn/avg makes, and learn; a grid whose net is of another
#     shape refused, -j without -n refused
#
# Run from project root: ./tests/host/nn_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in nn/fit.dis nn/apply.dis nn/avg.dis nn/tetrislearn.dis nn/tetrisplay.dis lib/nn.dis lib/tetrissim.dis tests/nn_test.dis tests/tetrissim_test.dis; do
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

# averaging, on nets small enough to say what the mean is
printf 'nn 1\ninputs 1\ndense 1 linear\nw\n2\nb\n0\n' > "$W/a.nn"
printf 'nn 1\ninputs 1\ndense 1 linear\nw\n4\nb\n2\n' > "$W/b.nn"
printf 'nn 1\ninputs 2\ndense 1 linear\nw\n4 4\nb\n2\n' > "$W/c.nn"
cat > "$W/avg.sh" <<RUN
load std
nn/avg $E/m.nn $E/a.nn $E/b.nn; echo AVG-\$status
echo 1 | nn/apply $E/m.nn
nn/avg $E/m2.nn $E/a.nn $E/c.nn >[2] /dev/null; echo SHAPE-\$status
nn/avg $E/m3.nn $E/a.nn $E/junk.nn >[2] /dev/null; echo JUNKAVG-\$status
nn/avg $E/a.nn $E/a.nn $E/b.nn; echo SELF-\$status
echo 1 | nn/apply $E/a.nn
RUN
out=$(emu -c1 -r"$ROOT" sh $E/avg.sh)
check "avg exits clean" "$(echo "$out" | grep -c '^AVG-$')" 1
check "the mean of 2x and 4x+2, at 1" "$(echo "$out" | sed -n 2p)" 4
check "nets of two shapes refused" "$(echo "$out" | grep -c '^SHAPE-.')" 1
check "a file that is no net refused by avg" "$(echo "$out" | grep -c '^JUNKAVG-.')" 1
check "a net averaged into itself" "$(echo "$out" | tail -1)" 4
check "nothing left beside a net written" "$(ls "$W" | grep -c '\.new$')" 0

# a grid in one emulator: two nodes and a loop of averages
mkdir -p "$W/grid"
printf 'nn 1\ninputs %d\ndense 1 linear\nw\n' 96 > "$W/other.nn"
awk 'BEGIN { for(i = 0; i < 96; i++) printf "0 "; print ""; print "b"; print "0" }' >> "$W/other.nn"
mkdir -p "$W/badgrid"; cp "$W/other.nn" "$W/badgrid/net.nn"
cat > "$W/grid.sh" <<RUN
load std
nn/tetrislearn -W 6 -H 10 -g 0 $E/grid/net.nn; echo NEW-\$status
cp $E/grid/net.nn $E/net0.nn
nn/tetrislearn -W 6 -H 10 -s 2 -j $E/grid -n one -g 150 $E/one.nn > $E/one.log &
nn/tetrislearn -W 6 -H 10 -s 3 -j $E/grid -n two -g 150 $E/two.nn > $E/two.log &
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 {
	sleep 2
	nn/avg $E/grid/net.nn $E/grid/nodes/*.nn >[2] /dev/null
}
nn/tetrislearn -W 6 -H 10 -j $E/badgrid -n x -g 1 $E/x.nn >[2] /dev/null; echo BADGRID-\$status
nn/tetrislearn -W 6 -H 10 -j $E/grid -g 1 $E/x.nn >[2] /dev/null; echo NONAME-\$status
nn/tetrislearn -W 6 -H 10 -j $E/grid -n a/b -g 1 $E/x.nn >[2] /dev/null; echo SLASH-\$status
RUN
out=$(emu -c1 -r"$ROOT" sh $E/grid.sh)
check "-g 0 makes a net" "$(echo "$out" | grep -c '^NEW-$')" 1
check "each node writes its net to the grid" "$(ls "$W/grid/nodes" | tr '\n' ' ')" "one.nn two.nn "
if cmp -s "$W/net0.nn" "$W/grid/net.nn"; then bad "the grid's net never averaged"; else ok "the grid's net is the nodes' mean"; fi
for n in one two; do
	last=$(awk '$1+0 > 0 { r = $2 } END { print r }' "$W/$n.log")
	echo "     node $n: $last rows a game at the end"
	check "node $n learned in the grid" "$(awk -v l="$last" 'BEGIN { print (l >= 3) }')" 1
done
check "a grid's net of another shape refused" "$(echo "$out" | grep -c '^BADGRID-.')" 1
check "-j without -n refused" "$(echo "$out" | grep -c '^NONAME-.')" 1
check "a name with a slash refused" "$(echo "$out" | grep -c '^SLASH-.')" 1

if [ $fails -eq 0 ]; then
	echo "PASS"
	exit 0
fi
echo "FAIL: $fails"
exit 1
