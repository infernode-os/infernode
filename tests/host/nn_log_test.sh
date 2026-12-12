#!/bin/bash
#
# tests/host/nn_log_test.sh
#
# nn-watch(1): what is out of the ordinary in a log, any log, as a
# pipeline of filters over nn(1):
#
#   - nn/events: a log's lines as "key event": the key a field, the
#     event the line's shape (numbers 0, long hex ids X, a # gone, so
#     many words); lines of nothing skipped; with no -k one key for all
#   - nn/window: the events before each event of its key and the event,
#     a 1 for each among the vocabulary's places (0 an event not in it,
#     1 before the first), named for the key; keys kept apart; -k; a
#     line that is not a key and an event, and no vocabulary, refused
#   - nn/pairs: minus the log of how often an event followed the one
#     before it in the ordinary files, one added to each count: the
#     numbers worked by hand
#   - nn/group: each name's greatest value, its mean with -m, all three
#     with -a, in the order the names came; a name with blanks whole
#   - nn/odd: the lines whose worst value, as a multiple of that
#     value's ordinary mean, is over the bar the ordinary set gives;
#     -q, -a; lines of another length refused
#   - the whole on a synthetic sshd log (tests/host/nnlog/gen_log.py):
#     a net fitted to ordinary sessions flags nearly every session
#     with something odd in it (many failed passwords, a root login,
#     forwards refused, lines out of order, a session with no login) at
#     under 2 ordinary sessions in 100, and more of them than the count
#     of pairs does; the same answers under -c0
#
# Run from project root: ./tests/host/nn_log_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in nn/events.dis nn/window.dis nn/pairs.dis nn/group.dis nn/odd.dis nn/fit.dis nn/loss.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

W="$ROOT/tmp/nn_log_test.$$"
rm -rf "$W"
mkdir -p "$W"
trap '[ -n "$KEEP" ] || rm -rf "$W"' EXIT
E=/tmp/nn_log_test.$$

fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails+1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', want '$3'"; fi; }
emu() { with_timeout 300 "$EMU" "$@" </dev/null 2>&1 | grep -v '^fs: fsqid'; }

cat > "$W/log" <<'LOG'
Dec 12 04:01:22 host sshd[101]: Connection from 10.0.0.5 port 51234
Dec 12 04:01:23 host sshd[101]: Accepted publickey for alice from 10.0.0.5 port 51234 ssh2: ED25519 SHA256:abcdef0123456789
Dec 12 04:01:23 host sshd[102]: Connection from 10.0.0.9 port 40000
Dec 12 04:01:24 host sshd[101]: session opened for user alice #1

Dec 12 04:01:25 host sshd[102]: Failed password for root from 10.0.0.9 port 40000
Dec 12 04:02:00 host sshd[101]: session closed for user alice
Dec 12 04:02:01 host sshd[103]:
LOG
printf '1 4 # a b\n1 4 # c\n1 4 # d\n2 4 # e\n' > "$W/calib"
printf '1 4 # x\n1 40 # y z\n9 4\n' > "$W/new"
printf '3 # s\n1 # t u\n\n5 # s\n# note\n2 # t u\n' > "$W/vals"
cat > "$W/t.sh" <<RUN
load std
cd $E
nn/events -k 5 -s 6 log > ev
nn/events -k 5 -s 6 -w 2 log > ev2
nn/events log > ev0
nn/events < log | wc -l > ev.n
echo deadbeef01 12ab '#x' | nn/events > ev.x
awk '{print \$2}' ev | sort | uniq > voc
nn/window -k 2 voc ev > win
nn/window voc < ev | awk '{print NF}' | sort | uniq > win3.nf
{echo k zzz; echo k Failed_password_for_root_from_0.0.0.0} | nn/window -k 1 voc > win.unk
nn/pairs ev < ev > pairs.out
{echo q never_seen} | nn/pairs ev > pairs.new
nn/group vals > g.max
nn/group -m vals > g.mean
nn/group -a < vals > g.all
nn/odd -q 0.3 calib new > odd.out
nn/odd -a calib < new > odd.all
nn/odd calib new > odd.def
echo a b c | nn/window voc >[2] /dev/null; echo W3-\$status > st
nn/window >[2] /dev/null; echo WU-\$status >> st
nn/window /nonesuch ev >[2] /dev/null; echo WV-\$status >> st
echo a b c | nn/pairs ev >[2] /dev/null; echo P3-\$status >> st
nn/pairs >[2] /dev/null; echo PU-\$status >> st
echo 1 2 3 | nn/odd calib >[2] /dev/null; echo OL-\$status >> st
nn/odd >[2] /dev/null; echo OU-\$status >> st
echo 1 2 '#' n | nn/group >[2] /dev/null; echo G2-\$status >> st
nn/events -k x -w 0 log >[2] /dev/null; echo EU-\$status >> st
RUN
emu -c1 -r"$ROOT" sh $E/t.sh

check "events: a key and a line's shape" "$(sed -n 2p "$W/ev")" "sshd[101]: Accepted_publickey_for_alice_from_0.0.0.0"
check "events: numbers 0, six words, the keys as they are" "$(sed -n 1p "$W/ev")" "sshd[101]: Connection_from_0.0.0.0_port_0"
check "events: a # is no # in an event" "$(sed -n 4p "$W/ev")" "sshd[101]: session_opened_for_user_alice__0"
check "events: a line of nothing and one with no event skipped" "$(wc -l < "$W/ev" | tr -d ' ')" 6
check "events -w: so many words" "$(sed -n 1p "$W/ev2")" "sshd[101]: Connection_from"
check "events with no -k: one key, the whole line" "$(sed -n 1p "$W/ev0")" "- Dec_0_0:0:0_host_sshd[0]:_Connection"
check "events reads its standard input" "$(tr -d ' \n' < "$W/ev.n")" 7
check "events: a long hex word an X" "$(cat "$W/ev.x")" "- X_0ab__x"
# the vocabulary, sorted: places 2.. are Accepted, Connection, Failed, session_closed, session_opened
check "window: before the first of its key, then the event" "$(sed -n 1p "$W/win")" "0 1 0 0 0 0 0 0 1 0 0 0 0 0 0 0 0 1 0 0 0 # sshd[101]:"
check "window: the one before first, then the one before that" "$(sed -n 4p "$W/win")" "0 0 1 0 0 0 0 0 0 0 1 0 0 0 0 0 0 0 0 0 1 # sshd[101]:"
check "window: another key has its own past" "$(sed -n 5p "$W/win")" "0 0 0 1 0 0 0 0 1 0 0 0 0 0 0 0 0 0 1 0 0 # sshd[102]:"
check "window: three before by default" "$(cat "$W/win3.nf")" 30
check "window: an event not in the vocabulary is place 0" "$(tr '\n' '|' < "$W/win.unk")" "0 1 0 0 0 0 0 1 0 0 0 0 0 0 # k|1 0 0 0 0 0 0 0 0 0 0 1 0 0 # k|"
# pairs in ev: ^ Connection 2, Connection Accepted 1, Connection Failed 1, Accepted opened 1, opened closed 1; 5 events
check "pairs: -log(3/8) for a Connection first" "$(sed -n 1p "$W/pairs.out")" ".9808292530117262 # sshd[101]:"
check "pairs: -log(2/8) for Accepted after Connection" "$(sed -n 2p "$W/pairs.out")" "1.3862943611198906 # sshd[101]:"
check "pairs: an event never seen, -log(1/8)" "$(cat "$W/pairs.new")" "2.0794415416798357 # q"
check "group: each name's greatest, in the order they came" "$(tr '\n' '|' < "$W/g.max")" "5 # s|2 # t u|"
check "group -m: the mean" "$(tr '\n' '|' < "$W/g.mean")" "4 # s|1.5 # t u|"
check "group -a: greatest, mean, how many" "$(tr '\n' '|' < "$W/g.all")" "5 4 2 # s|2 1.5 2 # t u|"
# means 1.25 and 4: scores .8 .8 .8 1.6; a share of .3 leaves the 2nd greatest the bar
check "odd: the lines over the bar, their score and which value" "$(tr '\n' '|' < "$W/odd.out")" "10.00 2 # y z|7.19 1|"
check "odd -a: every line's score" "$(tr '\n' '|' < "$W/odd.all")" "1.00 2 # x|10.00 2 # y z|7.19 1|"
check "odd: by default the bar is the greatest ordinary score" "$(awk '{ print $1 }' "$W/odd.def" | tr '\n' ' ')" "10.00 7.19 "
check "what is not theirs refused" "$(grep -c -- '-.' "$W/st")" 9

# the whole, on a log of sessions
python3 "$ROOT/tests/host/nnlog/gen_log.py" 1500 1 "$W/fit.log"
python3 "$ROOT/tests/host/nnlog/gen_log.py" 1000 2 "$W/calib.log"
python3 "$ROOT/tests/host/nnlog/gen_log.py" 1000 3 "$W/new.log" "$W/new.lab"
cat > "$W/e2e.sh" <<RUN
load std
cd $E
for f in fit calib new { nn/events -k 5 -s 6 \$f.log > \$f.ev }
awk '{print \$2}' fit.ev | sort | uniq > voc
layers=\`{awk 'END { print 3*(NR+2), 32, NR+2 }' voc}
nn/window voc fit.ev | nn/fit -l \$"layers -a relu -o softmax -n 15 -b 64 -r 0.003 log.nn > fit.out
nn/window voc calib.ev | nn/loss log.nn | nn/group > calib.net
nn/window voc new.ev | nn/loss log.nn | nn/group | nn/odd -q 0.01 calib.net > new.net.odd
nn/pairs fit.ev < calib.ev | nn/group > calib.pairs
nn/pairs fit.ev < new.ev | nn/group | nn/odd -q 0.01 calib.pairs > new.pairs.odd
RUN
t0=$(date +%s.%N)
emu -c1 -r"$ROOT" sh $E/e2e.sh
t1=$(date +%s.%N)
score() {	# model -> "falsealarms caught of"
	awk 'FILENAME ~ /lab$/ { lab[$1] = $2; n++; next } { if($NF in lab) h++; else fa++ } END { print fa+0, h+0, n }' "$W/new.lab" "$W/new.$1.odd"
}
net=$(score net); pairs=$(score pairs)
echo "     $(wc -l < "$W/fit.log" | tr -d ' ') + $(wc -l < "$W/calib.log" | tr -d ' ') + $(wc -l < "$W/new.log" | tr -d ' ') lines, both models, in $(echo "$t1 $t0" | awk '{ printf "%.1f", $1 - $2 }') s"
echo "     the net:   $(echo $net | awk '{ print $2 " of " $3 " odd sessions flagged, " $1 " of 800 ordinary ones" }')"
echo "     the pairs: $(echo $pairs | awk '{ print $2 " of " $3 " odd sessions flagged, " $1 " of 800 ordinary ones" }')"
for k in bruteforce root forward order nologin; do
	echo "       $k: net $(awk -v k=$k 'FILENAME ~ /lab$/ { if($2 == k) lab[$1] = 1; next } $NF in lab { h++ } END { print h+0 }' "$W/new.lab" "$W/new.net.odd")/40, pairs $(awk -v k=$k 'FILENAME ~ /lab$/ { if($2 == k) lab[$1] = 1; next } $NF in lab { h++ } END { print h+0 }' "$W/new.lab" "$W/new.pairs.odd")/40"
done
check "the net flags nearly every odd session" "$(echo $net | awk '{ print ($2 >= 190) }')" 1
check "and under 2 ordinary sessions in 100" "$(echo $net | awk '{ print ($1 <= 16) }')" 1
check "more than the count of pairs does" "$(echo "$net $pairs" | awk '{ print ($2 > $5 + 20) }')" 1
cp "$W/new.net.odd" "$W/c1.odd"
emu -c0 -r"$ROOT" sh $E/e2e.sh
if cmp -s "$W/c1.odd" "$W/new.net.odd"; then ok "the same sessions and scores interpreted"; else bad "-c0 and -c1 differ"; diff "$W/c1.odd" "$W/new.net.odd" | head -5; fi

if [ $fails -eq 0 ]; then
	echo "PASS"
	exit 0
fi
echo "FAIL: $fails"
exit 1
