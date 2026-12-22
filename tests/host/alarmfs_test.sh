#!/bin/sh
#
# alarmfs_test.sh — alarmfs(4), timers and one-off alarms, through
# tests/alarm/drive.sh: what is not a time refused and nothing kept of
# it; alarms listed the soonest first, cancelled by number and all; words
# with a new line in them one line; an alarm told to every reader of
# event when due, one set later but due sooner first; new answering with
# the alarm it made; done taking away what came due and nothing else; kept
# over a restart, the one that came due meanwhile told late, once.  And
# /lib/sh/alarmring: chime and words, the words never run, the volume put
# up and back (media(3)'s fake), silent once done.  And the alarm tool in
# an agent's name space: times in the machine's own zone, which it cannot
# change.
#
. "$(dirname "$0")/common.sh"
set -u
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/alarmfs.dis" ] || { echo "SKIP: alarmfs not built"; exit 77; }
T=tmp/alarmfs_test.$$
D="$ROOT/$T"
mkdir -p "$D/refuse" "$D/ring" "$D/keep" "$D/sound" "$D/tool"
trap 'rm -rf "$D"' EXIT
cd "$ROOT"
run() { with_timeout 40 "$EMU" -r"$ROOT" /dis/sh.dis /tests/alarm/drive.sh "/$T/$1" "$2" </dev/null >"$D/$1/log.$2" 2>&1 || true; }
run refuse refuse &
run ring ring &
run tool tool &
(run keep keep1; sleep 3; run keep keep2) &
(export INFERNODE_MEDIA_FAKE=20; run sound sound) &
wait
failed=0
f() { cat "$D/$1" 2>/dev/null; }
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; shift; for x; do echo "  $x:"; f "$x" | sed 's/^/    /'; done; failed=1; }
has() { if f "$1" | grep -Eq -- "$2"; then ok "$3"; else no "$3" "$1"; fi; }
is() { if [ "$(f "$1")" = "$2" ]; then ok "$3"; else no "$3" "$1"; fi; }
for r in refuse/log.refuse ring/log.ring keep/log.keep1 keep/log.keep2 sound/log.sound tool/log.tool; do
	grep -q '^R done' "$D/$r" || { no "the driver did not finish" "$r"; }
done
[ "$(f refuse/ls | tr '\n' ' ')" = "/tmp/alm/ctl /tmp/alm/event /tmp/alm/list /tmp/alm/new " ] && ok "its files" || no "its files" refuse/ls
[ "$(f refuse/refused | grep -c '^refused')" = 18 ] && ok "18 that are no command or no time, refused" || no "refused" refuse/refused
is refuse/still "" "and nothing kept of them"
[ "$(f refuse/order | awk '{print $1, $4, $5}' | tr '\n' ,)" = "1 set tea,3 set ,2 set two," ] && ok "the soonest first, a new line in the words a space" || no "order" refuse/order
[ "$(f refuse/after | awk '{print $1}' | tr '\n' ,)" = "3,2," ] && ok "one cancelled" || no "cancel" refuse/after
is refuse/none "" "all cancelled"
[ "$(f ring/ev1.end | awk '{print $1, $4, $5, ($3 <= 1)}' | tr '\n' ,)" = "2 near one 1,3 asked  1," ] && ok "each told when due, within a second or so" || no "event" ring/ev1.end
cmp -s "$D/ring/ev1.end" "$D/ring/ev2.end" && ok "both readers told the same" || no "two readers" ring/ev1.end ring/ev2.end
has ring/new '^3 [0-9]+ [45] set asked$' "new answers with the alarm it made"
has ring/due '^2 [0-9]+ -[0-9]+ due near one$' "once due it stays, due"
far=$(f ring/due | awk '$1 == 1 {print $2}')
[ "$(f ring/wake.far)" = "wake $far" ] || [ "$(f ring/wake.far)" = "wake $(f ring/new | awk '{print $2}')" ] && ok "the machine asked to be awake for the next" || no "wake" ring/wake.far ring/due
has ring/due '^1 [0-9]+ [0-9]+ set far$' "and the other is set"
[ "$(f ring/done | grep -c ' due ')" = 0 ] && f ring/done | grep -q ' set far' && ok "done takes away the due alone" || no "done" ring/done
has keep/late.end '^1 [0-9]+ [1-9][0-9]* while away$' "over a restart, one missed is told late"
[ "$(f keep/late.end | wc -l)" = 1 ] && ok "once" || no "once" keep/late.end
[ "$(f keep/kept | awk '{print $1, $4, $5}' | tr '\n' ,)" = "1 due while,2 set later,3 set next," ] && ok "the rest kept, and numbers go on" || no "kept" keep/kept
is sound/chime.end alarm "alarmring: the chime"
is sound/say.end '$home `{echo no} ; Tea; is ready' "its words said, and not run"
has sound/vol.loud '^media 60$' "at the alarm's volume, louder than media's"
has sound/vol.after '^media 20$' "and media's put back"
is sound/chime.after "" "silent once done"
has tool/set '^set: 1: .* 09:00:00, .* left: Good morning\.$' "the tool: set, the time as the user's clock has it"
has tool/tlist '^1: .* 09:00:00, ' "and listed so"
has tool/tzone 'NST -12600' "an agent's tools can read the zone"
has tool/twrite '^error' "and not write it"
is tool/zone 'NST -12600 NST -12600' "which is as it was"
has tool/tls '^error|not exist' "nor see the alarms, which are the alarm tool's"
has tool/bad '^error: when: ' "what is no time, refused with what is"
is tool/none "" "cancelled"
[ $failed = 0 ] && echo "alarmfs_test: PASS"
exit $failed
