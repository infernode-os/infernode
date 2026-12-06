#!/bin/bash
#
# tests/host/slack9p_test.sh
#
# slack9p(4) against a fake Slack (tests/host/slack/fake_slack.py): its
# Web API and Socket Mode's WebSocket over TLS the client verifies, the
# test's CA bound over /lib/certs, the tokens in factotum.
#
#   - connect: auth.test, the users, the conversations; ctl's status line
#     with the team, the user and the socket up
#   - channels/ and dm/ (a direct conversation named by its user), a
#     channel's info, its history oldest first with Slack's markup made
#     plain (a mention, a channel, a link, &amp;) and a second line folded
#   - post: a message written goes out by chat.postMessage, with &, <, >
#     escaped; to a direct conversation too
#   - feed and event: a reader waiting on a channel's feed and on the
#     workspace's event gets each message as Socket Mode brings it, each
#     envelope acknowledged; a message from another user; a message in
#     another channel not on this feed
#   - Socket Mode's disconnect: the socket opened again and messages
#     after it still delivered
#   - the message layer: msg9p's generic ninepsrc reading the
#     workspace's event (bound under /n) makes each message a
#     notification
#   - boot.sh's own lines for Slack (the fake's address the one change):
#     the workspace slack.conf names connected, its event a message
#     source, a message in it a notification
#   - refused: a workspace whose token Slack refuses (the reason in ctl),
#     one with no key in factotum (said, and factotum not asked), a
#     second connect of a name, an empty post; disconnect
#
# Run from project root: ./tests/host/slack9p_test.sh [-v]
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
for f in dis/slack9p.dis dis/auth/factotum.dis dis/lib/websocket.dis dis/veltro/msg9p.dis dis/veltro/ninepsrc.dis; do
    [[ -f "$ROOT/$f" ]] || { echo "SKIP: $f not built"; exit 77; }
done
for c in python3 openssl; do
    command -v $c >/dev/null || { echo "SKIP: $c not found"; exit 77; }
done
# CNSA mode keeps TLS to its own groups, which Python's servers lack
unset CNSAMODE

D=$(mktemp -d)
PIDS=
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf "$D"' EXIT
cd "$ROOT"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/ca.key" -out "$D/ca.pem" -days 2 -subj "/CN=testca" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/srv.key" -out "$D/srv.csr" -subj "/CN=127.0.0.1" 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1\nbasicConstraints=CA:FALSE\n' > "$D/srv.ext"
openssl x509 -req -in "$D/srv.csr" -CA "$D/ca.pem" -CAkey "$D/ca.key" -CAcreateserial \
    -days 2 -extfile "$D/srv.ext" -out "$D/srv.pem" 2>/dev/null
mkdir -p "$D/certs"
openssl x509 -in "$D/ca.pem" -outform der -out "$D/certs/testca.der"
[[ -s "$D/certs/testca.der" && -s "$D/srv.pem" ]] || { echo "FAIL: openssl made no certificates"; exit 1; }

python3 -I "$ROOT/tests/host/slack/fake_slack.py" --cert "$D/srv.pem" --key "$D/srv.key" \
    --log "$D/slack.log" > "$D/port" 2>"$D/err" &
PIDS="$PIDS $!"
for i in $(seq 50); do [[ -s "$D/port" ]] && break; sleep 0.1; done
P=$(head -1 "$D/port")
[[ -n "$P" ]] || { echo "FAIL: the fake Slack did not start"; cat "$D/err"; exit 1; }
API=https://127.0.0.1:$P/api

# boot.sh's own lines for Slack, with the fake's address the one change
mkdir -p "$D/veltro/sources"
echo boot > "$D/veltro/sources/slack.conf"
{ echo 'load std'; awk '/^# Slack — only/ { on = 1 } on { print } on && /^}$/ { exit }' lib/lucifer/boot.sh; } |
    sed "s|/dis/slack9p.dis|/dis/slack9p.dis -a $API|" > "$D/slackboot.sh"
grep -q 'register slack-' "$D/slackboot.sh" || { echo "FAIL: no Slack block in boot.sh"; exit 1; }

W=/mnt/slack/test
T=$D/transcript
with_timeout 120 "$EMU" -r"$ROOT" /dis/sh.dis -c "path=(/dis /dis/cmd .)
bind '#U*'$D/certs /lib/certs
mount -ac {mntgen} /n
mount -ac {mntgen} /mnt
bind -c '#U*'$D /n/t
auth/factotum
echo 'key proto=pass service=slack dom=test user=alice !password=xoxp-test' > /mnt/factotum/ctl
echo 'key proto=pass service=slack-socket dom=test user=alice !password=xapp-test' > /mnt/factotum/ctl
echo 'key proto=pass service=slack dom=bad user=alice !password=xoxp-wrong' > /mnt/factotum/ctl
echo 'key proto=pass service=slack dom=boot user=alice !password=xoxp-test' > /mnt/factotum/ctl
echo 'key proto=pass service=slack-socket dom=boot user=alice !password=xapp-test' > /mnt/factotum/ctl
slack9p
echo connect test 'api=$API' > /mnt/slack/ctl
sleep 3

echo '<<< 01 status >>>'
cat /mnt/slack/ctl
echo '<<< 02 lists >>>'
ls $W $W/channels $W/dm
echo '<<< 03 info >>>'
cat $W/channels/general/info
echo '<<< 04 history >>>'
cat $W/channels/general/history
echo '<<< 05 dmhistory >>>'
cat $W/dm/bob/history

{cat $W/channels/general/feed > /n/t/feed.out} &
{cat $W/event > /n/t/event.out} &
sleep 1
echo '<<< 06 post >>>'
echo 'hi all, 1 < 2 & so on' > $W/channels/general/post
echo '!from bob welcome' > $W/channels/general/post
echo 'over here' > $W/channels/ops/post
echo 'just you' > $W/dm/bob/post
sleep 2

echo '<<< 07 reconnect >>>'
echo '!disconnect' > $W/channels/ops/post
sleep 4
cat /mnt/slack/ctl
echo 'after the reconnect' > $W/channels/general/post
sleep 2

echo '<<< 10 msg >>>'
/dis/veltro/msg9p.dis >[2] /dev/null
bind /mnt/slack /n/slack
{cat /mnt/msg/notify > /n/t/notify.out} &
sleep 1
echo 'register slack /dis/veltro/ninepsrc.dis mounted=1 mountpt=/n/slack file=test/event name=slack' > /mnt/msg/ctl
sleep 1
echo '!from bob are you there?' > $W/dm/bob/post
sleep 3
cat /mnt/msg/status
echo

echo '<<< 08 refused >>>'
echo connect bad 'api=$API' > /mnt/slack/ctl
echo connect nokey 'api=$API' > /mnt/slack/ctl
echo connect test 'api=$API' > /mnt/slack/ctl
echo > $W/channels/general/post
sleep 2
cat /mnt/slack/ctl

echo '<<< 09 disconnect >>>'
echo disconnect test > /mnt/slack/ctl
ls /mnt/slack

echo '<<< 11 boot >>>'
bind '#U*'$D/veltro /lib/veltro
load std; run /n/t/slackboot.sh
sleep 3
echo '!from bob booted' > /mnt/slack/boot/dm/bob/post
sleep 3
cat /mnt/slack/ctl
cat /mnt/msg/status
echo

echo '<<< end >>>'
" </dev/null >"$T" 2>&1
info "$(cat "$T")"
info "feed: $(cat "$D/feed.out" 2>/dev/null)"
info "event: $(cat "$D/event.out" 2>/dev/null)"
info "slack: $(cat "$D/slack.log" 2>/dev/null)"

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
has() {	# file description pattern
    if grep -q -- "$3" "$D/$1" 2>/dev/null; then pass "$2"; else fail "$2: $1 has: $(cat "$D/$1" 2>/dev/null)"; fi
}
hasnt() {
    if grep -q -- "$3" "$D/$1" 2>/dev/null; then fail "$2: $1 has: $(cat "$D/$1")"; else pass "$2"; fi
}

grep -q '<<< end >>>' "$T" || fail "the script did not finish: $(tail -5 "$T")"

expect 01 "connected, with the team and the user" "^test connected team='Test Team' user=alice"
expect 01 "Socket Mode up" "socket=up"
expect 01 "three conversations" "channels=3"
expect 02 "channels: general" "channels/general$"
expect 02 "channels: ops" "channels/ops$"
expect 02 "a direct conversation named by its user" "dm/bob$"
expect 02 "the workspace's event file" "/test/event$"
expect 03 "info: id, name, topic, purpose, members" "^topic Everything$"
expect 03 "info: the channel's id" "^id C1$"
expect 04 "history oldest first: a mention made a name" "^1690000001.000100 alice hello @bob$"
expect 04 "a second line folded with a tab" "^	second line$"
expect 04 "a channel and a link made plain, &amp; undone" "^1690000002.000200 bob see #ops & the page (https://example.org)$"
expect 05 "a direct conversation's history" "bob psst$"
has slack.log "a post sent by chat.postMessage, &, < and > escaped" "^post C1 hi all, 1 &lt; 2 &amp; so on$"
has slack.log "a post to a direct conversation" "^post D1 just you$"
has feed.out "the feed has the message posted, as Socket Mode brought it" "alice hi all, 1 < 2 & so on$"
has feed.out "the feed has another user's message" "bob welcome$"
hasnt feed.out "the feed has nothing of another channel" "over here"
has feed.out "a message after Socket Mode reconnected" "alice after the reconnect$"
has event.out "event: the channel and the message" "^#general [0-9.]* bob welcome$"
has event.out "event: another channel" "^#ops [0-9.]* alice over here$"
has event.out "event: a direct conversation named @user" "^@bob [0-9.]* alice just you$"
if [[ "$(grep -c '^ack env-' "$D/slack.log")" -ge 5 ]]; then pass "every envelope acknowledged"; else fail "acks: $(cat "$D/slack.log")"; fi
if [[ "$(grep -c '^socket open' "$D/slack.log")" -ge 2 ]]; then pass "07 Socket Mode's disconnect: the socket opened again"; else fail "07 sockets: $(cat "$D/slack.log")"; fi
expect 10 "the message layer has Slack as a source" "^slack"
has notify.out "a Slack message reached msg9p as a notification" "@bob [0-9.]* bob are you there?"
expect 08 "a refused token: the workspace disconnected, saying why" "^bad disconnected (auth.test: invalid_auth)"
expect 08 "no key: said, factotum not asked" "^nokey disconnected (no key in factotum for service=slack dom=nokey)"
expect 08 "a second connect of a name refused" "test is connected: disconnect it first"
expect 08 "an empty post refused" "empty message"
expect 11 "boot.sh: the workspace named in slack.conf connected" "^boot connected"
expect 11 "boot.sh: its event registered as a message source" "^slack-boot"
has notify.out "boot.sh: a message in it reached msg9p" "@bob [0-9.]* bob booted"
out=$(slice 09)
if ! echo "$out" | grep -q '^/mnt/slack/test$'; then pass "09 disconnected: the workspace gone"; else fail "09 disconnect: $out"; fi
expect 09 "a reader waiting on its feed told it is disconnected" "error reading /mnt/slack/test/channels/general/feed: test: disconnected"
expect 09 "and one waiting on its event" "error reading /mnt/slack/test/event: test: disconnected"

echo ""
echo "Total: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
