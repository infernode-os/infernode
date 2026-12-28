#!/bin/sh
#
# calendar_today_test.sh — what calendar9p(4)'s today and upcoming list,
# in New York on the days the clocks change, the clock set to them.
#
# Midnight was taken with the offset of the time of asking: on the
# morning of 1 November 2026 that day's own all-day event was not
# today's, and on 8 March the event of the night before was.  And an
# event was listed on the day it began alone: a conference on its first.
#
# Runs on any emulator build, headless included.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f dis/calendar9p.dis ] || { echo "SKIP: dis/calendar9p.dis not built"; exit 77; }

D=$(mktemp -d "$ROOT/.caltoday.XXXXXX")
trap 'rm -rf "$D"' EXIT
mkdir "$D/store" "$D/mnt"
ev()
{
	printf 'BEGIN:VEVENT\nUID:%s\nDTSTART%s\nDTEND%s\nSUMMARY:%s\n%sEND:VEVENT\n' "$1" "$2" "$3" "$1" "${4:-}"
}
{
	echo BEGIN:VCALENDAR
	ev conference ';VALUE=DATE:20261029' ';VALUE=DATE:20261103'
	ev over ';VALUE=DATE:20261030' ';VALUE=DATE:20261101'
	ev theday ';VALUE=DATE:20261101' ';VALUE=DATE:20261102'
	ev overnight :20261031T220000 :20261101T013000
	ev nightbefore :20261031T233000 :20261031T234500
	ev noon :20261101T120000 :20261101T130000
	ev late :20261101T233000 :20261101T235000
	ev trip :20261031T100000 :20261103T120000
	ev nextday :20261102T001500 :20261102T003000
	ev springnight :20260307T233000 :20260307T234500
	ev springnext :20260309T001500 :20260309T003000
	# a day of 23 hours, every week: over the day after, all the same
	ev weekly ';VALUE=DATE:20260308' ';VALUE=DATE:20260309' 'RRULE:FREQ=WEEKLY;UNTIL=20260320
'
	echo END:VCALENDAR
} > "$D/store/w.ics"
T=/${D##*/}
cat > "$D/run.sh" <<X
bind /locale/US_Eastern /locale/timezone
calendar9p -m $T/mnt
echo 1793541600000000 > /dev/time
echo connect l $T/store > $T/mnt/ctl
echo '== nov'; cat $T/mnt/today
echo 1772974800000000 > /dev/time
echo '== mar'; cat $T/mnt/today
echo '== week'; cat $T/mnt/upcoming
echo 1773061200000000 > /dev/time
echo '== next'; cat $T/mnt/today
echo '== end'
echo halt > '#c/sysctl'
X
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g64x64 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/log" 2>&1 || true

rc=0
check()		# what, part
{
	sed -n "/^== $2\$/,/^== /p" "$D/log" | grep -v '^==' | sed 's/  *\[l\/w\]$//' > "$D/got"
	cat > "$D/want"
	if cmp -s "$D/want" "$D/got"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"; diff "$D/want" "$D/got" || true; rc=1
	fi
}
check "the day the clocks go back: all of it, and what is still going on" nov <<'X'
# 2026-11-01 — today's calendar
2026-10-29 (all day)  conference
2026-10-31 10:00-2026-11-03 12:00  trip
2026-10-31 22:00-01:30  overnight
(all day)    theday
12:00-13:00  noon
23:30-23:50  late
X
check "the day they go forward: not the night before" mar <<'X'
# 2026-03-08 — today's calendar
(all day)    weekly
X
check "the week from it" week <<'X'
# next 7 days from 2026-03-08
2026-03-08 (all day)  weekly
2026-03-09 00:15-00:30  springnext
X
check "the day after: a day is over at midnight" next <<'X'
# 2026-03-09 — today's calendar
00:15-00:30  springnext
X
[ $rc -eq 0 ] || cat "$D/log"
exit $rc
