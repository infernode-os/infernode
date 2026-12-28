#!/bin/bash
#
# tests/host/nn_test.sh
#
# nn(2), a neural network made and trained in Limbo, and the commands
# over it:
#
#   - nn_test under -c0 and -c1
#   - nn/fit learns exclusive or from four lines and nn/apply answers
#     them; fit goes on from a net that exists; a line of the wrong
#     length and a net that is none are refused
#   - nn/fit -t held: the loss on examples not fitted to, a pass a line
#   - nn/fit with more examples than the heap holds (emu -pheap=8m):
#     refused saying so, nothing written, a net there untouched
#   - nn/loss: a line of the loss for each example, each output's own
#     with -e; a # and what follows names an example, ignored by fit
#     and copied to their output by apply and loss
#   - nn/avg: the mean of two nets weight by weight, nets of two shapes
#     and a file that is none refused; nothing left beside a net written
#
# A learner that plays a game, and a grid of them, are in the ML demos
# repository (infernode-ml-demos, tetris/test.sh).
#
# Run from project root: ./tests/host/nn_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in nn/fit.dis nn/apply.dis nn/avg.dis nn/loss.dis lib/nn.dis tests/nn_test.dis; do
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
	for t in nn_test; do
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

# loss, and examples with names
printf '0 0 0 # a\n0 1 1 # b c\n1 0 1\n# note\n1 1 0 #d\n' > "$W/named"
printf '1 3 # one\n' > "$W/lin"
printf 'nn 1\ninputs 1\ndense 2 linear\nw\n2 4\nb\n0 2\n' > "$W/two.nn"
printf '1 2 5 # p\n' > "$W/lin2"
cat > "$W/loss.sh" <<RUN
load std
nn/fit -l '2 8 1' -o sigmoid -n 2000 -r 0.01 $E/n.nn $E/named > $E/nfit.out; echo NFIT-\$status
nn/apply $E/n.nn $E/named > $E/napply.out
nn/loss $E/n.nn $E/named > $E/nloss.out; echo LOSS-\$status
nn/loss $E/a.nn $E/lin
nn/loss -e $E/two.nn $E/lin2
nn/loss $E/n.nn $E/ask >[2] /dev/null; echo LSHORT-\$status
nn/loss '' $E/lin >[2] $E/noname; echo NONAME-\$status
RUN
printf 'nn 1\ninputs 1\ndense 1 linear\nw\n2\nb\n0\n' > "$W/a.nn"
out=$(emu -c1 -r"$ROOT" sh $E/loss.sh)
check "fit takes named examples" "$(echo "$out" | grep -c '^NFIT-$')" 1
if cmp -s "$W/nfit.out" "$W/fit.out"; then ok "and learns as from the same unnamed"; else bad "names changed the learning"; fi
check "apply copies the names" "$(sed 's/^[^#]*//' "$W/napply.out" | tr '\n' '|')" "# a|# b c||# d|"
check "loss exits clean" "$(echo "$out" | grep -c '^LOSS-$')" 1
check "a loss a line, small, named" "$(awk '$1 < 0.001 { n++ } END { print n }' "$W/nloss.out")" 4
check "loss copies the names" "$(sed 's/^[^#]*//' "$W/nloss.out" | tr '\n' '|')" "# a|# b c||# d|"
check "2x at 1 against 3: loss 1" "$(echo "$out" | grep -c '^1 # one$')" 1
check "each output's error with -e" "$(echo "$out" | grep -c '^0 1 # p$')" 1
check "a net with no name refused" "$(echo "$out" | grep -c '^NONAME-net')" 1
check "a line with no outputs refused by loss" "$(echo "$out" | grep -c '^LSHORT-.')" 1

# a held file: a third number a pass, the loss on it
printf '0 0 0\n0 1 1\n1 0 1\n' > "$W/three"
printf '1 1 0\n' > "$W/fourth"
cat > "$W/held.sh" <<RUN
load std
nn/fit -l '2 8 1' -o sigmoid -n 300 -r 0.01 -t $E/fourth $E/h.nn $E/three > $E/held.out; echo HELD-\$status
nn/loss $E/h.nn $E/fourth > $E/held.loss
nn/fit -l '2 8 1' -o sigmoid -n 300 -r 0.01 $E/h2.nn $E/three > $E/plain.out
nn/fit -n 1 -t $E/short $E/h.nn $E/three >[2] /dev/null; echo HSHORT-\$status
nn/fit -n 1 -t /nonesuch $E/h.nn $E/three >[2] /dev/null; echo HNONE-\$status
RUN
out=$(emu -c1 -r"$ROOT" sh $E/held.sh)
check "fit -t exits clean" "$(echo "$out" | grep -c '^HELD-$')" 1
check "three numbers a pass" "$(awk '{ print NF }' "$W/held.out" | sort -u)" 3
check "the third is nn/loss's on the held file after the last pass" "$(tail -1 "$W/held.out" | awk '{ print $3 }')" "$(awk '{ print $1 }' "$W/held.loss")"
if cmp -s "$W/h.nn" "$W/h2.nn"; then ok "the held file changes nothing fitted"; else bad "the held file changed the net"; fi
check "three of four taught: the fourth not learned" "$(tail -1 "$W/held.out" | awk '{ print ($2 < 0.05 && $3 > 0.2) }')" 1
check "a held file of the wrong shape, and none, refused" "$(echo "$out" | grep -c '^H[A-Z]*-.')" 2

# more examples than the heap holds: refused whole, nothing written,
# a net that was there as it was, and the next command runs
awk 'BEGIN { for(i = 0; i < 12000; i++){ for(j = 0; j < 163; j++) printf "0 "; print "1 # k" } }' > "$W/big.ex"
awk 'BEGIN { for(i = 0; i < 700000; i++) print "0 0 0" }' > "$W/many.ex"
cat > "$W/mem.sh" <<RUN
load std
echo 0 0 0 | nn/fit -l '2 1' -n 1 $E/keep.nn > /dev/null; cp $E/keep.nn $E/keep.before
nn/fit -l '123 32 41' -a relu -o softmax -n 2 $E/mem.nn $E/big.ex >[2] $E/mem.err; echo NEW-\$status
nn/fit -n 1 $E/keep.nn $E/many.ex >[2] /dev/null; echo CONT-\$status
cmp $E/keep.nn $E/keep.before && echo KEPT
echo 1 2 3 | nn/fit -l '2 1' -n 1 $E/after.nn > /dev/null; echo AFTER-\$status
RUN
out=$(emu -c1 -pheap=8m -r"$ROOT" sh $E/mem.sh)
check "more examples than the heap holds refused" "$(echo "$out" | grep -c '^NEW-memory$')" 1
check "saying so" "$(grep -c '^fit: out of memory' "$W/mem.err")" 1
check "no net and no part of one written" "$(ls "$W" | grep -c '^mem\.nn')" 0
check "fitting on from a net refused the same way" "$(echo "$out" | grep -c '^CONT-memory$')" 1
check "the net that was there as it was" "$(echo "$out" | grep -c '^KEPT$')" 1
check "and the next fit runs" "$(echo "$out" | grep -c '^AFTER-$')" 1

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

if [ $fails -eq 0 ]; then
	echo "PASS"
	exit 0
fi
echo "FAIL: $fails"
exit 1
