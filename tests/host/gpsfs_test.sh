#!/bin/sh
#
# gpsfs_test.sh — gpsfs(4), a GPS receiver at /mnt/gps, through
# tests/gps/drive.sh: its files listed; a recorded log read as a source
# gives the last fix (attr=value), the position, the satellites in view
# and used, the command read back from ctl; a log replayed at the pace
# of its times, event giving each fix as it comes and nmea each
# sentence; a network feed of NMEA and gpsd (asked for NMEA by ?WATCH)
# as sources; refused: a baud rate for a file with no ctl, a missing
# file, an unknown command, a baud rate that is no number, a sentence
# with a bad checksum written to feed; stop; sentences written to feed
# taken as the receiver's, event telling of the fix and of its loss,
# position then refused; a second gpsfs finds it served.  The fake
# feeds are tests/host/gps/fake_feed.py.
#
# And what anyone on the network can send to a port gpsfs listens to:
# an AIS sentence that says it is part 1 of 200000000 (the array for
# its parts took the heap, and the exception ended the one proc that
# serves every file), a heading of 1e20 (brought into 0..360 by taking
# 360 off, for ever, in that same proc), numbers past any field, bytes
# that are no sentence: gpsfs still answers, with the fix sent beside
# them, and status counts what it refused.  More than 64 opens of event
# and nmea are refused.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/gpsfs.dis" ] || { echo "SKIP: dis/gpsfs.dis not built"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: python3 not found"; exit 77; }

T=tmp/gpsfs_test.$$
D="$ROOT/$T"
mkdir -p "$D"
PIDS=""
trap 'for p in $PIDS; do kill $p 2>/dev/null || true; done; rm -rf "$D"' EXIT

F="$ROOT/tests/host/gps/fake_feed.py"
python3 -I "$F" track "$D/track.nmea"
python3 -I "$F" feed "$D/feed.nmea"
# serve mode -> its port
serve() {
	pf="$D/$1.port"
	python3 -I "$F" "$1" "$D/$1.log" > "$pf" 2>"$D/$1.err" &
	PIDS="$PIDS $!"
	for i in $(seq 50); do [ -s "$pf" ] && break; sleep 0.1; done
	head -1 "$pf"
}
PN=$(serve nmea)
PG=$(serve gpsd)
[ -n "$PN" ] && [ -n "$PG" ] || { echo "FAIL: a fake feed did not start"; cat "$D"/*.err; exit 1; }
python3 -I "$F" garmin "$D/garmin.txt"
UN=$(python3 -I "$F" port)
UG=$(python3 -I "$F" port)
python3 -I "$F" udpnmea "$UN" 2>"$D/udpnmea.err" &
PIDS="$PIDS $!"
python3 -I "$F" udpgdl90 "$UG" 2>"$D/udpgdl90.err" &
PIDS="$PIDS $!"
UH=$(python3 -I "$F" port)
python3 -I "$F" udphostile "$UH" 2>"$D/udphostile.err" &
PIDS="$PIDS $!"

cd "$ROOT"
with_timeout 90 "$EMU" -r"$ROOT" /dis/sh.dis /tests/gps/drive.sh "/$T" "$PN" "$PG" "$UN" "$UG" "$UH" \
	</dev/null >"$D/log" 2>&1 || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
f() { cat "$D/$1" 2>/dev/null || true; }
has() { f "$1" | grep -q -- "$2"; }

if ! grep -q '^R done' "$D/log"; then
	if [ -f "$D/err.hostile" ] && [ ! -s "$D/traffic.hostile" ]; then
		fail "gpsfs stopped answering after the hostile datagrams: $(grep -i 'broken\|not taken' "$D/log" | head -2 | tr '\n' ' ')"
	else
		fail "the driver did not finish"
	fi
	tail -20 "$D/log"; exit 1
fi

[ "$(f ls | tr '\n' ' ')" = "/mnt/gps/ctl /mnt/gps/event /mnt/gps/feed /mnt/gps/fix /mnt/gps/nmea /mnt/gps/position /mnt/gps/satellites /mnt/gps/status /mnt/gps/time /mnt/gps/traffic " ] &&
	pass "its files" || fail "ls: $(f ls | tr '\n' ' ')"
[ "$(f status.start)" = "state=nosource link=none sentences=0 bad=0 suspect=0" ] &&
	pass "nothing at first" || fail "status: $(f status.start)"

want="time=2026-10-31T14:32:02Z lat=40.784200 lon=-74.416667 alt=76.0 speed=2.57 course=90.0 mode=3d q=gps sats=7 hdop=1.1 vdop=1.6 pdop=2.0 err=5.0 verr=6.5 origin=recorded"
[ "$(f fix.file)" = "$want" ] && pass "a log as a source: the last fix" ||
	fail "fix: '$(f fix.file)'"
[ "$(f position.file)" = "40.784200 -74.416667" ] && pass "position" ||
	fail "position: '$(f position.file)'"
[ "$(f satellites.file | tr '\n' '|')" = "gps 4 45 270 38 1|gps 9 10 20 22 1|gps 12 5 300 - 1|" ] &&
	pass "satellites in view and used" || fail "satellites: '$(f satellites.file | tr '\n' '|')'"
[ "$(f ctl.file)" = "source /$T/track.nmea" ] && pass "ctl reads the command" ||
	fail "ctl: '$(f ctl.file)'"
has status.file "^state=fix link=closed source=/$T/track.nmea origin=recorded sentences=15 bad=0 suspect=0 age=" &&
	pass "status: the log read to its end" || fail "status: '$(f status.file)'"

early=$(f events.early | tr -d ' '); late=$(f events.late | tr -d ' ')
[ "${early:-9}" -le 2 ] && [ "$late" = 3 ] &&
	pass "a replay is paced by its times ($early fixes after a second, $late at the end)" ||
	fail "replay: $early fixes after a second, $late at the end"
# a new source: its first fix is given at its first sentence, before
# the receiver is known to send more; the next once all have come
[ "$(f events | sed -n 1p)" = "time=2026-10-31T14:32:00Z lat=40.784000 lon=-74.416667 speed=2.57 course=90.0 mode=2d q=gps origin=recorded" ] &&
	[ "$(f events | sed -n 2p)" = "time=2026-10-31T14:32:01Z lat=40.784100 lon=-74.416667 alt=76.0 speed=2.57 course=90.0 mode=3d q=gps sats=7 hdop=1.1 vdop=1.6 pdop=2.0 err=5.0 verr=6.5 origin=recorded" ] &&
	pass "event gives each fix" || fail "events: $(f events | tr '\n' '|')"
[ "$(f nmea | grep -c .)" -ge 15 ] && f nmea | head -1 | grep -q '^\$GPRMC,143200.00,A' &&
	! f nmea | grep -q "$(printf '\r')" &&
	pass "nmea gives each sentence, as a line" || fail "nmea: $(f nmea | head -3)"

[ -z "$(f err.tcp)" ] && [ "$(f position.tcp)" = "51.500000 -74.416667" ] &&
	pass "a network feed as a source" || fail "tcp: '$(f err.tcp)' '$(f position.tcp)'"
[ -z "$(f err.gpsd)" ] && [ "$(f position.gpsd)" = "51.500000 -74.416667" ] &&
	grep -q '^?WATCH={"enable":true,"nmea":true}' "$D/gpsd.log" &&
	pass "gpsd as a source, asked for NMEA" ||
	fail "gpsd: '$(f err.gpsd)' '$(f position.gpsd)' sent '$(f gpsd.log)'"
has status.gpsd "link=open source=tcp!127.0.0.1!$PG " && pass "status names the source" ||
	fail "status: '$(f status.gpsd)'"

# a marine gateway over UDP: variation, heading, AIS
[ -z "$(f err.udp)" ] && [ "$(f ctl.udp)" = "source udp!*!$UN" ] &&
	pass "a UDP port listened to" || fail "udp: '$(f err.udp)' '$(f ctl.udp)'"
f fix.udp | grep -Eq '^time=[0-9T:.Z-]+ lat=53\.543200 lon=9\.987600 alt=4\.0 speed=3\.09 course=90\.0 mcourse=88\.0 heading=92\.5 mheading=90\.5 mode=3d q=gps sats=9 hdop=0\.8 magvar=2\.0$' &&
	pass "variation and heading: course and heading, true and magnetic" || fail "fix: '$(f fix.udp)'"
f traffic.udp | grep -q '^kind=ais id=211234560 lat=53.543200 lon=9.987600 speed=6.3 course=87.6 heading=88 age=' &&
	pass "an AIS ship in traffic" || fail "traffic: '$(f traffic.udp)'"
f nmea | grep -q '^!AIVDM,1,1,,A,139Lg00P1s0ef3PN' && pass "AIS sentences in nmea" ||
	fail "nmea has no AIS: $(f nmea | grep -c .) lines"

# an ADS-B receiver
[ -z "$(f err.gdl90)" ] && pass "GDL 90 listened to" || fail "gdl90: '$(f err.gdl90)'"
f fix.gdl90 | grep -Eq '^time=[0-9T:.Z-]+ lat=39\.999998 lon=-74\.000001 baroalt=914\.4 speed=51\.44 course=90\.0 mode=2d q=gps err=15\.0$' &&
	pass "own-ship: position (to GDL 90's 2e-5 degrees), pressure altitude, speed, track, NACp" || fail "fix: '$(f fix.gdl90)'"
f traffic.gdl90 | grep -q '^kind=adsb id=ab4549 lat=44.907067 lon=-122.994862 alt=1524 speed=63.3 course=45.0 climb=0.3 name=N825V cat=light age=' &&
	pass "ADS-B traffic: the specification's N825V" || fail "traffic: '$(f traffic.gdl90)'"
f nmea | grep -q '^\$PGRMZ,3000,f,2\*' && pass "own-ship written as NMEA in nmea (PGRMZ)" ||
	fail "nmea has no PGRMZ: $(f nmea | grep PGRMZ | head -2)"

# Garmin Aviation
f fix.garmin | grep -Eq '^time=[0-9T:.Z-]+ lat=40\.684333 lon=-74\.398833 alt=213\.4 speed=23\.15 course=77\.1 mcourse=90\.0 mode=3d q=gps magvar=-12\.9 origin=recorded$' &&
	pass "Garmin Aviation output: the last group" || fail "fix: '$(f fix.garmin)'"

has err.tcplisten "only udp is listened for" && has err.netbaud "a baud rate is for a serial port" &&
	pass "a listen on tcp, a baud rate for a network: refused" ||
	fail "refusals: '$(f err.tcplisten)' '$(f err.netbaud)'"
has err.baud "track.nmeactl: b4800" && pass "a baud rate for a file with no ctl refused" ||
	fail "baud: '$(f err.baud)'"
has err.missing "does not exist" && pass "a missing source refused" || fail "missing: '$(f err.missing)'"
has err.bogus "unknown command bogus" && pass "an unknown command refused" || fail "bogus: '$(f err.bogus)'"
has err.badbaud "bad baud rate 4k8" && pass "a baud rate that is no number refused" ||
	fail "badbaud: '$(f err.badbaud)'"
has err.feed "bad sentence: checksum mismatch" && pass "a bad sentence written to feed refused" ||
	fail "feed: '$(f err.feed)'"

[ -z "$(f ctl.stop)" ] && has status.stop "link=none" && ! has status.stop "source=" &&
	pass "stop" || fail "stop: '$(f ctl.stop)' '$(f status.stop)'"

[ "$(f events.feed | tr '\n' '|')" = "time=2026-10-31T09:00:00Z lat=-33.866667 lon=151.200000 speed=0.00 course=0.0 mode=2d q=gps origin=fed|time=2026-10-31T09:00:01Z lat=-33.866683 lon=151.200000 speed=0.00 course=0.0 mode=2d q=gps origin=fed|time=2026-10-31T09:00:02Z mode=none origin=fed|" ] &&
	pass "feed: each fix, and its loss, told by event" ||
	fail "events.feed: '$(f events.feed | tr '\n' '|')'"
[ -z "$(f position.lost)" ] && has err.lost "no fix" && pass "position refused with no fix" ||
	fail "lost: '$(f position.lost)' '$(f err.lost)'"
[ "$(f tool.position)" = "error: no fix" ] && pass "the gps tool reaches the posted gpsfs from a name space without the mount" ||
	fail "tool: '$(f tool.position)'"
# sentences written to do harm
[ -z "$(f err.hostile)" ] && has status.hostile "^state=fix link=open source=udp!\*!$UH " &&
	pass "gpsfs answers after an AIS part 1 of 200000000, headings of 1e20 and bytes that are no sentence" ||
	fail "after the hostile datagrams: '$(f err.hostile)' status '$(f status.hostile)'"
bad=$(f status.hostile | sed -n 's/.* bad=\([0-9]*\) .*/\1/p')
[ -n "$bad" ] && [ "$bad" -ge 2 ] && pass "status counts what was refused (bad=$bad)" ||
	fail "status after refused sentences: '$(f status.hostile)'"
f fix.hostile | grep -Eq '^time=[0-9T:.Z-]+ lat=53\.543200 lon=9\.987600 speed=3\.09 course=90\.0 mcourse=88\.0 mode=2d q=gps hdop=0\.8 magvar=2\.0$' &&
	pass "the fix is the good sentences': no heading, altitude or satellite count from the others" ||
	fail "fix after the hostile datagrams: '$(f fix.hostile)'"
[ "$(f traffic.hostile | grep -c .)" = 1 ] && has traffic.hostile '^kind=flarm id=DD8F12 lat=53\.544098 lon=9\.989112 speed=30\.0 climb=-1\.4 cat=glider age=' &&
	pass "an aircraft with a track of 1e20 is heard, with no course" ||
	fail "traffic after the hostile datagrams: '$(f traffic.hostile)'"
n=$(grep -c 'too many opens' "$D/err.opens" 2>/dev/null || true)
[ "${n:-0}" -ge 8 ] && has status.opens "^state=" && pass "opens of event past 64 are refused ($n of 72), and status reads" ||
	fail "72 more opens of event: ${n:-0} refused; status '$(f status.opens)'"

[ "$(f twice)" = "-33.866667 151.200000" ] && has twice.after "^-33.883333 151.216667" &&
	pass "a file read in pieces is one fix, though another came between" ||
	fail "read in pieces: '$(f twice)' then '$(f twice.after)'"
# open on demand
[ "$(f demand.ctl)" = "demand 2 source tcp!127.0.0.1!$PN" ] && has demand.before "^state=nofix link=rest" &&
	pass "demand: not opened until it is read" || fail "demand: '$(f demand.ctl)' '$(f demand.before)'"
[ -n "$(f demand.position)" ] && has demand.open "^state=fix link=open" &&
	pass "demand: a read opens it and has a fix" || fail "demand read: '$(f demand.position)' '$(f demand.open)'"
has demand.rest "link=rest" && ! has demand.rest "state=fix" && has demand.again "lat=" &&
	pass "demand: closed after its seconds, the fix forgotten, and opened again" ||
	fail "demand rest: '$(f demand.rest)' again '$(f demand.again)'"
has demand.held "link=open" && has demand.letgo "link=rest" &&
	pass "demand: held open by a reader of event, closed when it goes" ||
	fail "demand held: '$(f demand.held)' let go '$(f demand.letgo)'"
has err.demand1 "does not exist" && has err.demand2 "does not exist" && has err.demand0 "usage: demand" && has demand.fail "link=error" &&
	pass "demand: a source that cannot be opened is told of by each read" ||
	fail "demand failure: '$(f err.demand1)' '$(f err.demand2)' '$(f err.demand0)' '$(f demand.fail)'"

has again "served already" && pass "a second gpsfs finds it served" || fail "again: '$(f again)'"

[ $failed = 0 ] && echo "gpsfs_test: PASS"
exit $failed
