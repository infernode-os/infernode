#!/bin/bash
#
# tests/host/calendar9p_test.sh
#
# Integration tests for calendar9p (INFR-9) — local ICS backend.
#
# Covers the /mnt/cal surface end-to-end against a staged .ics store:
#   - mount /mnt/cal succeeds; root lists ctl, accounts, today,
#     upcoming, alerts
#   - connect <name> <store-dir> loads calendars from .ics files
#   - account ctl reports connected + calendar/event counts
#   - calendars/<cal>/events/<uid>/ field files serve event data
#   - today/upcoming expand a daily RRULE into the query window
#   - duplicate connect is rejected; bad connects create nothing
#   - ctl add creates an event in a new calendar file
#   - disconnect removes the account; sync on a missing account is
#     tolerated (server stays alive)
#   - draft queues a proposal (with location and note) that pending
#     shows and no calendar has; the same draft twice is one proposal;
#     a calendar name that is a path, an unknown account, an end
#     before its start, an unknown line and a control character are
#     refused; deny drops one; approve adds one, once
#
# Run from project root: ./tests/host/calendar9p_test.sh [-v]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
SH="/dis/sh.dis"
VERBOSE=0

while getopts "v" opt; do
    case $opt in
        v) VERBOSE=1 ;;
        *) echo "Usage: $0 [-v]"; exit 1 ;;
    esac
done

if [[ -t 1 ]]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'
    BOLD='\033[1m'; NC='\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; BOLD=''; NC=''
fi

PASSED=0; FAILED=0; SKIPPED=0

pass()  { local msg="$1"; echo -e "${GREEN}PASS${NC}: $msg"; PASSED=$((PASSED+1)); return 0; }
fail()  { local msg="$1"; echo -e "${RED}FAIL${NC}: $msg"; FAILED=$((FAILED+1)); return 0; }
skip()  { local msg="$1"; echo -e "${YELLOW}SKIP${NC}: $msg"; SKIPPED=$((SKIPPED+1)); return 0; }
info()  { local msg="$1"; [[ "$VERBOSE" -eq 1 ]] && echo "  $msg" || true; return 0; }

echo -e "${BOLD}calendar9p integration tests${NC}"
echo ""

[[ -x "$EMU" ]] || { echo "ERROR: emu not found at $EMU" >&2; exit 1; }
[[ -f "$ROOT/dis/calendar9p.dis" ]] || {
    skip "calendar9p.dis not found — build calendar9p first";
    echo "Total: $PASSED passed, $FAILED failed, $SKIPPED skipped";
    exit 0; }

# ── Stage the ICS stores (visible inside emu as /tmp/...) ──────────
STORE="$ROOT/tmp/.caltest-store"
OTHER="$ROOT/tmp/.caltest-other"
DRAFTS="$ROOT/tmp/.caltest-drafts"
cleanup() { rm -rf "$STORE" "$OTHER" "$DRAFTS" "$ROOT/tmp/evil.ics"; }
trap cleanup EXIT
cleanup
mkdir -p "$STORE" "$OTHER" "$DRAFTS"

# work.ics: one fixed-date event + one all-day daily recurrence that is
# guaranteed to land in today's window regardless of host timezone.
cat > "$STORE/work.ics" <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//caltest//EN
BEGIN:VEVENT
UID:ev1@test
DTSTART:20260315T100000Z
DTEND:20260315T110000Z
SUMMARY:March planning
LOCATION:Room 9
END:VEVENT
BEGIN:VEVENT
UID:daily@test
DTSTART;VALUE=DATE:20260101
SUMMARY:Daily check
RRULE:FREQ=DAILY
END:VEVENT
END:VCALENDAR
EOF
cp "$STORE/work.ics" "$OTHER/other.ics"

# Proposals, as an agent's calendar tool writes them to /mnt/cal/draft.
printf 'alice proposed 20301210T140000 20301210T150000 Coffee with Dana\nlocation Kopi Tiam, Bras Basah\nnote Agreed in WhatsApp chat with Dana\n' > "$DRAFTS/good"
printf 'alice proposed 20301209T090000 20301209T100000 Something to deny\n' > "$DRAFTS/deny"
printf 'alice ../evil 20301210T140000 20301210T150000 Escape\n' > "$DRAFTS/path"
printf 'nosuch proposed 20301210T140000 20301210T150000 Nobody\n' > "$DRAFTS/acct"
printf 'alice proposed 20301210T150000 20301210T140000 Backwards\n' > "$DRAFTS/order"
printf 'alice proposed 20301210T140000 20301210T150000 Extra\nattendee mallory\n' > "$DRAFTS/line"
printf 'alice proposed 20301210T140000 20301210T150000 Ctl\001char\n' > "$DRAFTS/ctl"
printf 'alice proposed 20991230T140000 20991230T150000 Past 2037\n' > "$DRAFTS/late"

emu_c() {
    local name="$1" tout="$2" cmd="$3"
    local log="/tmp/.calendar9p-test-${name}.log"
    timeout "$tout" "$EMU" -r"$ROOT" "$SH" -c "path=(/dis /dis/cmd .); $cmd" \
            </dev/null >"$log" 2>&1
    local rc=$?
    OUTPUT=$(cat "$log")
    if [[ "$rc" -eq 0 ]] || [[ "$rc" -eq 124 ]]; then
        info "[$name] rc=$rc: $OUTPUT"
        return 0
    else
        info "[$name] error rc=$rc: $OUTPUT"
        return 1
    fi
}

# Run the whole exercise in one emu instance — account state is
# per-process. Each test below is a grep on the combined transcript.
TRANSCRIPT_LOG="/tmp/.calendar9p-test-transcript.log"
emu_c transcript 60 "
mount -ac {mntgen} /mnt
calendar9p &
sleep 1

echo '<<< 01 root-listing >>>'
ls /mnt/cal

echo '<<< 02 ctl-read-empty >>>'
cat /mnt/cal/ctl

echo '<<< 03 connect >>>'
echo connect alice /tmp/.caltest-store > /mnt/cal/ctl

echo '<<< 04 accounts-after-connect >>>'
ls /mnt/cal/accounts

echo '<<< 05 account-dir >>>'
ls /mnt/cal/accounts/alice

echo '<<< 06 account-ctl-read >>>'
cat /mnt/cal/accounts/alice/ctl

echo '<<< 07 calendars-listing >>>'
ls /mnt/cal/accounts/alice/calendars

echo '<<< 08 events-listing >>>'
ls /mnt/cal/accounts/alice/calendars/work/events

echo '<<< 09 event-fields >>>'
cat /mnt/cal/accounts/alice/calendars/work/events/ev1@test/summary
cat /mnt/cal/accounts/alice/calendars/work/events/ev1@test/location

echo '<<< 10 today >>>'
cat /mnt/cal/today

echo '<<< 11 upcoming >>>'
cat /mnt/cal/upcoming

echo '<<< 12 connect-duplicate-state >>>'
echo connect alice /tmp/.caltest-other > /mnt/cal/ctl >[2] /dev/null
cat /mnt/cal/accounts/alice/ctl

echo '<<< 13 connect-missing-path-state >>>'
echo connect bob /tmp/.caltest-nosuch > /mnt/cal/ctl >[2] /dev/null
ls /mnt/cal/accounts

echo '<<< 14 unknown-verb-state >>>'
echo nonsense > /mnt/cal/ctl >[2] /dev/null
ls /mnt/cal/accounts

echo '<<< 15 add-event >>>'
echo add alice added 20301211T100000 20301211T110000 Added by test > /mnt/cal/ctl
ls /mnt/cal/accounts/alice/calendars

echo '<<< 20 draft >>>'
cat /tmp/.caltest-drafts/good > /mnt/cal/draft
cat /mnt/cal/pending
echo '<<< 21 not-on-calendar >>>'
ls /mnt/cal/accounts/alice/calendars
echo '<<< 22 draft-twice >>>'
cat /tmp/.caltest-drafts/good > /mnt/cal/draft
cat /mnt/cal/pending
echo '<<< 23 bad-drafts >>>'
cat /tmp/.caltest-drafts/path > /mnt/cal/draft
cat /tmp/.caltest-drafts/acct > /mnt/cal/draft
cat /tmp/.caltest-drafts/order > /mnt/cal/draft
cat /tmp/.caltest-drafts/line > /mnt/cal/draft
cat /tmp/.caltest-drafts/ctl > /mnt/cal/draft
cat /tmp/.caltest-drafts/late > /mnt/cal/draft
echo '<<< 24 pending-after-bad >>>'
cat /mnt/cal/pending
echo '<<< 25 deny >>>'
cat /tmp/.caltest-drafts/deny > /mnt/cal/draft
echo deny 2 > /mnt/cal/deny
cat /mnt/cal/pending
echo '<<< 26 approve >>>'
echo approve 1 > /mnt/cal/approve
ls /mnt/cal/accounts/alice/calendars
cat /mnt/cal/pending
echo '<<< 27 approve-again >>>'
echo approve 1 > /mnt/cal/approve
echo deny 2 > /mnt/cal/deny
echo '<<< 28 approved-event >>>'
cat /mnt/cal/accounts/alice/calendars/proposed/events/*/location

echo '<<< 16 disconnect >>>'
echo disconnect alice > /mnt/cal/ctl
ls /mnt/cal/accounts

echo '<<< 17 sync-missing-alive >>>'
echo sync nosuch > /mnt/cal/ctl >[2] /dev/null
ls /mnt/cal

echo '<<< end >>>'
" || true

cp "/tmp/.calendar9p-test-transcript.log" "$TRANSCRIPT_LOG" 2>/dev/null || true

slice() {
    awk -v num="$1" '
        $0 ~ ("<<< " num " ") { capture = 1; next }
        capture && /<<< / { exit }
        capture { print }
    ' "$TRANSCRIPT_LOG"
}

# === Test 1: root listing ===
out=$(slice 01)
if echo "$out" | grep -q ctl && echo "$out" | grep -q accounts \
        && echo "$out" | grep -q today && echo "$out" | grep -q upcoming \
        && echo "$out" | grep -q alerts && echo "$out" | grep -q draft \
        && echo "$out" | grep -q pending && echo "$out" | grep -q approve \
        && echo "$out" | grep -q deny; then
    pass "01 root lists ctl, accounts, today, upcoming, alerts, draft, pending, approve, deny"
else
    fail "01 root listing incomplete: $out"
fi

# === Test 2: ctl reads as empty (write-only file) ===
out=$(slice 02)
nbytes=$(echo -n "$out" | wc -c)
if [[ "$nbytes" -le 1 ]]; then
    pass "02 /ctl reads empty (write-only semantics)"
else
    fail "02 /ctl read returned non-empty: $out"
fi

# === Test 3: connect a local ICS store (no error) ===
out=$(slice 03)
if [[ -z "$out" ]]; then
    pass "03 connect alice /tmp/.caltest-store — no error"
else
    fail "03 connect produced unexpected output: $out"
fi

# === Test 4: accounts dir lists alice ===
out=$(slice 04)
if echo "$out" | grep -q alice; then
    pass "04 account 'alice' visible under /accounts"
else
    fail "04 alice not listed under /accounts: $out"
fi

# === Test 5: account dir contains ctl and calendars ===
out=$(slice 05)
if echo "$out" | grep -q ctl && echo "$out" | grep -q calendars; then
    pass "05 /accounts/alice contains ctl and calendars"
else
    fail "05 /accounts/alice missing ctl or calendars: $out"
fi

# === Test 6: account ctl reports connected + counts ===
out=$(slice 06)
if echo "$out" | grep -q "connected /tmp/.caltest-store calendars 1 events 2"; then
    pass "06 account ctl reports connected store with 1 calendar, 2 events"
else
    fail "06 account ctl unexpected output: $out"
fi

# === Test 7: calendars dir lists the ics-derived calendar ===
out=$(slice 07)
if echo "$out" | grep -q work; then
    pass "07 calendar 'work' loaded from work.ics"
else
    fail "07 calendars listing missing 'work': $out"
fi

# === Test 8: events dir lists both UIDs ===
out=$(slice 08)
if echo "$out" | grep -q "ev1@test" && echo "$out" | grep -q "daily@test"; then
    pass "08 events dir lists ev1@test and daily@test"
else
    fail "08 events listing incomplete: $out"
fi

# === Test 9: event field files ===
out=$(slice 09)
if echo "$out" | grep -q "March planning" && echo "$out" | grep -q "Room 9"; then
    pass "09 event summary/location field files serve event data"
else
    fail "09 event field files wrong: $out"
fi

# === Test 10: today expands the daily recurrence ===
out=$(slice 10)
if echo "$out" | grep -q "Daily check"; then
    pass "10 /mnt/cal/today contains the daily recurring event"
else
    fail "10 today missing recurring event: $out"
fi

# === Test 11: upcoming expands it too ===
out=$(slice 11)
if echo "$out" | grep -q "Daily check"; then
    pass "11 /mnt/cal/upcoming contains the daily recurring event"
else
    fail "11 upcoming missing recurring event: $out"
fi

# === Test 12: duplicate connect rejected — original store preserved ===
out=$(slice 12)
if echo "$out" | grep -q "caltest-store" && ! echo "$out" | grep -q "caltest-other"; then
    pass "12 duplicate connect rejected (alice still on original store)"
else
    fail "12 duplicate connect should be rejected; got: $out"
fi

# === Test 13: connect with missing path — bob must not appear ===
out=$(slice 13)
if ! echo "$out" | grep -q bob; then
    pass "13 connect with missing store path rejected (no 'bob')"
else
    fail "13 connect with missing path should not create account: $out"
fi

# === Test 14: unknown verb — accounts unchanged ===
out=$(slice 14)
if echo "$out" | grep -q alice && ! echo "$out" | grep -q bob; then
    pass "14 unknown ctl verb rejected (state unchanged)"
else
    fail "14 unknown ctl verb should not change state: $out"
fi

# === Test 15: add creates an event in a new calendar ===
out=$(slice 15)
if echo "$out" | grep -q added; then
    pass "15 ctl add created calendar 'added' in the store"
else
    fail "15 add verb did not create the calendar: $out"
fi

# === Test 20: a draft is queued, with its location and note ===
out=$(slice 20)
if echo "$out" | grep -q "^1 alice proposed 20301210T140000 20301210T150000 Coffee with Dana$" \
        && echo "$out" | grep -q "When: 2030-12-10 14:00 to 2030-12-10 15:00" \
        && echo "$out" | grep -q "Location: Kopi Tiam, Bras Basah" \
        && echo "$out" | grep -q "Note: Agreed in WhatsApp chat with Dana"; then
    pass "20 draft queued; pending shows it with when, location and note"
else
    fail "20 pending after draft: $out"
fi

# === Test 21: a proposal is on no calendar ===
out=$(slice 21)
if ! echo "$out" | grep -q proposed; then
    pass "21 a proposal is not on any calendar"
else
    fail "21 calendar 'proposed' exists before approval: $out"
fi

# === Test 22: the same draft twice is one proposal ===
out=$(slice 22)
if [[ $(echo "$out" | grep -c '^[0-9]') -eq 1 ]]; then
    pass "22 the same draft twice is one proposal"
else
    fail "22 draft twice: $out"
fi

# === Test 23: bad drafts refused, each saying why ===
out=$(slice 23)
ok=1
for why in "bad calendar name" "no such account: nosuch" "end before start" \
           "unknown line 'attendee'" "summary has a control character" \
           "time outside 1970 to 2037"; do
    echo "$out" | grep -q "$why" || { ok=0; info "missing: $why"; }
done
out24=$(slice 24)
if [[ "$ok" -eq 1 ]] && [[ $(echo "$out24" | grep -c '^[0-9]') -eq 1 ]] \
        && [[ ! -e "$ROOT/tmp/evil.ics" ]]; then
    pass "23 path, account, order, unknown line, control character and a year past 2037 refused; nothing queued or written"
else
    fail "23 bad drafts: $out / pending: $out24"
fi

# === Test 25: deny drops a proposal ===
out=$(slice 25)
if ! echo "$out" | grep -q "Something to deny" && echo "$out" | grep -q "^1 alice"; then
    pass "25 deny 2 dropped it; 1 still pending"
else
    fail "25 deny: $out"
fi

# === Test 26: approve adds it and takes it off pending ===
out=$(slice 26)
if echo "$out" | grep -q proposed && ! echo "$out" | grep -q '^1 alice' \
        && grep -qF 'LOCATION:Kopi Tiam\, Bras Basah' "$STORE/proposed.ics" \
        && grep -q "SUMMARY:Coffee with Dana" "$STORE/proposed.ics"; then
    pass "26 approve 1 added the event (with its location) and consumed the proposal"
else
    fail "26 approve: $out / $(cat "$STORE/proposed.ics" 2>/dev/null)"
fi

# === Test 27: an id is acted on once ===
out=$(slice 27)
if echo "$out" | grep -q "approve: no proposal 1" && echo "$out" | grep -q "deny: no proposal 2" \
        && [[ $(grep -c "BEGIN:VEVENT" "$STORE/proposed.ics") -eq 1 ]]; then
    pass "27 approve and deny of a consumed id refused; one event"
else
    fail "27 approve again: $out"
fi

# === Test 28: the approved event is served ===
out=$(slice 28)
if echo "$out" | grep -q "Kopi Tiam, Bras Basah"; then
    pass "28 the approved event's location is served"
else
    fail "28 approved event: $out"
fi

# === Test 16: disconnect removes the account ===
out=$(slice 16)
if ! echo "$out" | grep -q alice; then
    pass "16 disconnect removed alice"
else
    fail "16 alice still present after disconnect: $out"
fi

# === Test 17: sync on missing account tolerated; server alive ===
out=$(slice 17)
if echo "$out" | grep -q accounts; then
    pass "17 server alive after sync on missing account"
else
    fail "17 server unresponsive after bad sync: $out"
fi

echo ""
echo -e "Total: ${GREEN}$PASSED passed${NC}, ${RED}$FAILED failed${NC}, ${YELLOW}$SKIPPED skipped${NC}"

rm -f "$TRANSCRIPT_LOG" /tmp/.calendar9p-test-*.log 2>/dev/null

if [[ "$FAILED" -gt 0 ]]; then
    exit 1
fi
exit 0
