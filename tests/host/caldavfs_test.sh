#!/bin/bash
#
# tests/host/caldavfs_test.sh
#
# caldavfs against a CalDAV server (tests/host/caldavfs/fake_caldav.py),
# a collection shaped as Google's, over TLS whose certificate the client
# verifies (the test's own CA bound over /lib/certs, as in
# mail9p_imap_test.sh), signed in with a factotum proto=oauth key's
# bearer token.  Then calendar9p over the tree.
#
#   - the first sync: the calendar's directory, named by its calendar
#     id, its displayname, its objects by file name (%40 decoded), an
#     object's iCalendar; status
#   - a file made: PUT under its name, with no If-Match, then listed
#   - a file rewritten: PUT If-Match the version read
#   - a change on the server: a write over it refused (412), said on
#     close; a sync (REPORT sync-collection) brings the server's version
#   - a file removed: DELETE If-Match, then gone
#   - refused here, nothing sent: a name not ending .ics, an object that
#     is not iCalendar, an http URL
#   - calendar9p connected to the tree: upcoming shows the server's
#     daily event; add makes the event a file of its own, PUT to the
#     server, its answer waited for
#   - a token the server refuses: sync fails, saying to sign in again
#
# Run from project root: ./tests/host/caldavfs_test.sh [-v]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
VERBOSE=0
[[ "${1:-}" = -v ]] && VERBOSE=1

PASSED=0; FAILED=0
pass()  { echo "PASS: $1"; PASSED=$((PASSED+1)); }
fail()  { echo "FAIL: $1"; FAILED=$((FAILED+1)); }
info()  { [[ "$VERBOSE" -eq 1 ]] && echo "  $1" || true; }

[[ -x "$EMU" ]] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/caldavfs.dis dis/calendar9p.dis dis/lib/caldav.dis dis/auth/factotum.dis; do
    [[ -f "$ROOT/$f" ]] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null || { echo "SKIP: python3 not found"; exit 77; }
command -v openssl >/dev/null || { echo "SKIP: openssl not found"; exit 77; }

D=$(mktemp -d)
PIDS=
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf "$D"' EXIT
cd "$ROOT"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/testca.key" -out "$D/testca.pem" -days 2 -subj "/CN=testca" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/good.key" -out "$D/good.csr" -subj "/CN=good" 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1\nbasicConstraints=CA:FALSE\n' > "$D/good.ext"
openssl x509 -req -in "$D/good.csr" -CA "$D/testca.pem" -CAkey "$D/testca.key" \
    -CAcreateserial -days 2 -extfile "$D/good.ext" -out "$D/good.pem" 2>/dev/null
mkdir -p "$D/certs" "$D/x"
openssl x509 -in "$D/testca.pem" -outform der -out "$D/certs/testca.der"
[[ -s "$D/certs/testca.der" && -s "$D/good.pem" ]] || { echo "FAIL: openssl made no certificates"; exit 1; }

python3 -I "$ROOT/tests/host/caldavfs/fake_caldav.py" --cert "$D/good.pem" --key "$D/good.key" \
    --log "$D/dav.log" --token tok-1 --touch "$D/x/touch" > "$D/port" 2>"$D/dav.err" &
PIDS="$PIDS $!"
for i in $(seq 50); do [[ -s "$D/port" ]] && break; sleep 0.1; done
P=$(head -1 "$D/port")
[[ -n "$P" ]] || { echo "FAIL: the fake server did not start"; cat "$D/dav.err"; exit 1; }

C=/n/gcal/test@example.com
URL="https://127.0.0.1:$P/caldav/v2/test%40example.com/events"
T=$D/transcript
with_timeout 90 "$EMU" -r"$ROOT" /dis/sh.dis -c "path=(/dis /dis/cmd .)
bind '#U*'$D/certs /lib/certs
bind -c '#U*'$D/x /tmp
mount -ac {mntgen} /n
mount -ac {mntgen} /mnt
auth/factotum
echo 'key proto=oauth service=caldav dom=127.0.0.1 user=test@example.com !access_token=tok-1' > /mnt/factotum/ctl

echo '<<< 01 mount >>>'
caldavfs -i 3600 -m /n/gcal $URL
ls /n/gcal

echo '<<< 02 status >>>'
cat /n/gcal/status

echo '<<< 03 objects >>>'
ls $C

echo '<<< 04 displayname >>>'
cat $C/displayname

echo '<<< 05 object >>>'
cat $C/lunch.ics

echo '<<< 06 create >>>'
echo 'BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//test//EN
BEGIN:VEVENT
UID:made-here@test
DTSTART:20301211T100000Z
DTEND:20301211T110000Z
SUMMARY:Made here
END:VEVENT
END:VCALENDAR' > $C/made.ics
sleep 1
ls $C
cat $C/made.ics

echo '<<< 07 rewrite >>>'
echo 'BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//test//EN
BEGIN:VEVENT
UID:lunch@example.com
DTSTART:20260315T123000Z
DTEND:20260315T133000Z
SUMMARY:Lunch with Ada, later
END:VEVENT
END:VCALENDAR' > $C/lunch.ics
sleep 1
cat $C/lunch.ics

echo '<<< 08 conflict >>>'
echo lunch.ics > /tmp/touch
echo 'BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//test//EN
BEGIN:VEVENT
UID:lunch@example.com
DTSTART:20260315T140000Z
DTEND:20260315T150000Z
SUMMARY:Lunch, overwriting
END:VEVENT
END:VCALENDAR' > $C/lunch.ics
sleep 1

echo '<<< 09 sync >>>'
echo sync > /n/gcal/ctl
cat $C/lunch.ics

echo '<<< 10 remove >>>'
rm $C/made.ics
ls $C

echo '<<< 11 refused >>>'
sh -c 'echo x > $C/notes.txt'
sh -c 'echo hello > $C/bad.ics'
sleep 1
caldavfs -m /n/x http://127.0.0.1:$P/x
ls $C

echo '<<< 12 calendar9p >>>'
calendar9p &
sleep 1
echo connect gcal /n/gcal > /mnt/cal/ctl
cat /mnt/cal/accounts/gcal/ctl
cat /mnt/cal/upcoming

echo '<<< 13 add >>>'
echo add gcal test@example.com 20301212T090000Z 20301212T093000Z Dentist > /mnt/cal/ctl
ls $C
ls /mnt/cal/accounts/gcal/calendars/test@example.com/events

echo '<<< 14 bad-token >>>'
echo 'delkey proto=oauth service=caldav dom=127.0.0.1' > /mnt/factotum/ctl
echo 'key proto=oauth service=caldav dom=127.0.0.1 user=test@example.com !access_token=expired' > /mnt/factotum/ctl
echo sync > /n/gcal/ctl
cat /n/gcal/status

echo '<<< end >>>'
" </dev/null >"$T" 2>&1
info "$(cat "$T")"

slice() {
    awk -v num="$1" '
        $0 ~ ("<<< " num " ") { capture = 1; next }
        capture && /<<< / { exit }
        capture { print }
    ' "$T"
}
expect() {
    if slice "$1" | grep -q -- "$3"; then pass "$1 $2"; else fail "$1 $2: got: $(slice "$1")"; fi
}
refute() {
    if slice "$1" | grep -q -- "$3"; then fail "$1 $2: got: $(slice "$1")"; else pass "$1 $2"; fi
}
served() {
    if grep -q -- "$2" "$D/dav.log"; then pass "$1"; else fail "$1: the server saw: $(cat "$D/dav.log")"; fi
}
unserved() {
    if grep -q -- "$2" "$D/dav.log"; then fail "$1: the server saw: $(grep -- "$2" "$D/dav.log")"; else pass "$1"; fi
}

grep -q '<<< end >>>' "$T" || fail "the script did not finish: $(tail -5 "$T")"

expect 01 "the tree: ctl" "/n/gcal/ctl"
expect 01 "the tree: the calendar's directory, named by its calendar id" "/n/gcal/test@example.com$"
expect 02 "status: the calendar, its 2 events, synced" "^test@example.com url=.* events=2 synced=[1-9]"
refute 02 "status: no error" "error="
expect 03 "objects: displayname" "/displayname$"
expect 03 "objects: lunch.ics" "/lunch.ics$"
expect 03 "objects: a name sent with %40, decoded" "/standup@example.com.ics$"
expect 04 "displayname: the server's" "^Test calendar$"
expect 05 "an object's iCalendar" "^SUMMARY:Lunch with Ada"
served "01 every request signed with the bearer token" "auth=ok"
unserved "01 no request without it" "^P[A-Z]* .*auth=bad"
served "01 the first sync lists the collection" "^PROPFIND /caldav/v2/test%40example.com/events/ depth=1"
served "01 and fetches the objects in one multiget" "^REPORT .* kind=multiget"
served "06 a file made: PUT under its name, no If-Match" "^PUT /caldav/v2/test%40example.com/events/made.ics depth=- if-match=- auth=ok uid=made-here@test"
expect 06 "a file made: listed" "/made.ics$"
expect 06 "a file made: its iCalendar read back" "^SUMMARY:Made here"
served "07 a rewrite: PUT If-Match the version read" "^PUT /caldav/v2/test%40example.com/events/lunch.ics depth=- if-match=\"e"
expect 07 "a rewrite: read back" "SUMMARY:Lunch with Ada, later"
expect 08 "a change on the server since: the write refused, said on close" "not saved: the object changed on the server"
expect 09 "a sync brings the server's version" "SUMMARY:Moved: "
served "09 the sync asks what changed since its token" "^REPORT .* kind=sync"
served "10 a removal: DELETE If-Match" "^DELETE /caldav/v2/test%40example.com/events/made.ics depth=- if-match=\"e"
refute 10 "a removal: gone" "/made.ics$"
expect 11 "a name not ending .ics refused" "ending in .ics"
expect 11 "an object that is not iCalendar refused" "not iCalendar"
expect 11 "an http URL refused" "not an https URL"
unserved "11 nothing sent for them" "notes.txt\|bad.ics"
expect 12 "calendar9p: the account's calendar from the tree" "calendars 1 events 2"
expect 12 "calendar9p: upcoming shows the server's daily event" "Standup"
served "13 calendar9p's add: PUT of a file of its own" "^PUT /caldav/v2/test%40example.com/events/[0-9]*\.[0-9]*@infernode.ics depth=- if-match=- auth=ok uid=[0-9.]*@infernode"
expect 13 "calendar9p's add: the event's file on the server's calendar" "@infernode.ics$"
expect 13 "calendar9p's add: the event in calendar9p" "@infernode$"
expect 14 "a refused token: sync fails, saying to sign in again" "refused the sign-in (401): sign in again"
expect 14 "a refused token: status says so" "error=.*refused the sign-in"

echo ""
echo "Total: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
