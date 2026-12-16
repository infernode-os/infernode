#!/bin/bash
#
# tests/host/oauth_test.sh
#
# OAuth 2.0 from sign-in to mail: auth/oauth(8) signs in to a fake
# authorization server (tests/host/oauth/fake_oauth.py) over TLS the
# client verifies, the test's CA bound over /lib/certs, with connector
# manifests of the test's own bound over /lib/connectors; the browser is
# curl, which follows the authorization URL auth/oauth prints to its
# redirect on the loopback.  Then factotum's proto=oauth keys sign mail9p
# in to a fake IMAP server and a fake SMTP server with XOAUTH2.
#
#   - sign-in: PKCE (the server checks the verifier against the
#     challenge), the state, the code exchanged; a key for each of the
#     manifest's key lines in factotum, its secrets not listed
#   - the access token near its end (the server's live 30 s, refreshed
#     a minute before), so factotum refreshes it at each use, the server
#     rotating the refresh token and refusing the old: two connections,
#     a message sent, each with a token refreshed from the one before
#   - IMAP AUTHENTICATE XOAUTH2 and SMTP AUTH XOAUTH2 with it; a token
#     the server does not know refused, saying why
#   - the message layer's email source on the same keys: it watches the
#     inbox and sends an approved draft, with the token
#   - the device grant (-d): pending until the user approves the code
#   - refused: the user denying the sign-in, a connector with no
#     client_id (saying what to do), a key with a refresh token and no
#     client_id or token URL, a key with an http token URL
#   - the loopback port during a sign-in: a connection that says
#     nothing, a request with error= and the wrong state (it ended
#     the sign-in), a request line with no end; the redirect is then
#     taken and the sign-in finishes
#   - a device answer whose address is not https, or whose code has a
#     control character, refused
#   - an XOAUTH2 refusal that says the SASL response back (IMAP's NO
#     and its challenge, SMTP's 535 with and without a 334): the
#     error has neither the token nor its base64
#   - a second and third emu, factotum with a key file: a refresh
#     whose tokens have a line break and "key proto=pass ..." after it
#     is refused, and the key file read by another factotum holds no
#     key of the server's making (it held two); a token endpoint that
#     answers 307 is not followed (the refresh token and the client's
#     secret were posted where it said); a tokenurl that only begins
#     like the loopback (http://localhost.evil.example) refused
#
# Run from project root: ./tests/host/oauth_test.sh [-v]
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
for f in dis/mail9p.dis dis/veltro/msg9p.dis dis/veltro/sources/email.dis dis/auth/factotum.dis dis/auth/oauth.dis dis/auth/proto/oauth.dis dis/lib/oauth.dis; do
    [[ -f "$ROOT/$f" ]] || { echo "SKIP: $f not built"; exit 77; }
done
for c in python3 openssl curl; do
    command -v $c >/dev/null || { echo "SKIP: $c not found"; exit 77; }
done
# CNSA mode keeps TLS to its own groups, which Python's servers lack
unset CNSAMODE

D=$(mktemp -d)
PIDS=
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf "$D"' EXIT
cd "$ROOT"

ca() {
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
        -keyout "$D/$1.key" -out "$D/$1.pem" -days 2 -subj "/CN=$1" 2>/dev/null
}
cert() {	# name CA subjectAltName
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
        -keyout "$D/$1.key" -out "$D/$1.csr" -subj "/CN=$1" 2>/dev/null
    printf 'subjectAltName=%s\nbasicConstraints=CA:FALSE\n' "$3" > "$D/$1.ext"
    openssl x509 -req -in "$D/$1.csr" -CA "$D/$2.pem" -CAkey "$D/$2.key" \
        -CAcreateserial -days 2 -extfile "$D/$1.ext" -out "$D/$1.pem" 2>/dev/null
}
ca testca
cert good testca IP:127.0.0.1
mkdir -p "$D/certs" "$D/conn"
openssl x509 -in "$D/testca.pem" -outform der -out "$D/certs/testca.der"
[[ -s "$D/certs/testca.der" && -s "$D/good.pem" ]] || { echo "FAIL: openssl made no certificates"; exit 1; }
: > "$D/tokens"

start() {	# portfile command...
    local pf="$D/$1.port"; shift
    "$@" > "$pf" 2>"$pf.err" &
    PIDS="$PIDS $!"
    for i in $(seq 50); do [[ -s "$pf" ]] && break; sleep 0.1; done
    head -1 "$pf"
}
P_AS=$(start as python3 -I "$ROOT/tests/host/oauth/fake_oauth.py" --cert "$D/good.pem" --key "$D/good.key" \
    --log "$D/as.log" --tokens "$D/tokens" --ttl 30 --rotate --steal-log "$D/steal.log")
: > "$D/steal.log"
P_IMAPE=$(start imape python3 -I "$ROOT/tests/host/mail9p/fake_imap.py" --mode tls --cert "$D/good.pem" \
    --key "$D/good.key" --log "$D/imape.log" --tokens "$D/tokens" --scen authecho)
P_SMTPE=$(start smtpe python3 -I "$ROOT/tests/host/mail9p/fake_smtp.py" --mode tls --cert "$D/good.pem" \
    --key "$D/good.key" --log "$D/smtpe.log" --tokens "$D/tokens" --scen authecho)
P_SMTPF=$(start smtpf python3 -I "$ROOT/tests/host/mail9p/fake_smtp.py" --mode tls --cert "$D/good.pem" \
    --key "$D/good.key" --log "$D/smtpf.log" --tokens "$D/tokens" --scen authecho334)
P_IMAP=$(start imap python3 -I "$ROOT/tests/host/mail9p/fake_imap.py" --mode tls --cert "$D/good.pem" \
    --key "$D/good.key" --log "$D/imap.log" --tokens "$D/tokens")
P_SMTP=$(start smtp python3 -I "$ROOT/tests/host/mail9p/fake_smtp.py" --mode tls --cert "$D/good.pem" \
    --key "$D/good.key" --log "$D/smtp.log" --tokens "$D/tokens")
for p in "$P_AS" "$P_IMAP" "$P_SMTP" "$P_IMAPE" "$P_SMTPE" "$P_SMTPF"; do
    [[ -n "$p" ]] || { echo "FAIL: a fake server did not start"; cat "$D"/*.err; exit 1; }
done

AS=https://127.0.0.1:$P_AS
manifest() {	# name extra-lines...
    local n=$1; shift
    {
        echo "authorize $AS/authorize"
        echo "token $AS/token"
        echo "scope https://mail.example.com/"
        echo "param access_type offline"
        for l in "$@"; do echo "$l"; done
    } > "$D/conn/$n"
}
manifest mail "client_id test-client" "key service=imap dom=127.0.0.1" "key service=smtp dom=127.0.0.1"
manifest deny "client_id test-client" "param deny 1" "key service=imap dom=denied.example"
manifest dev "client_id test-client" "device $AS/device" "key service=imap dom=device.example"
manifest noid "about make a client of your own" "key service=imap dom=noid.example"
manifest mail2 "client_id test-client" "key service=imap dom=second.example"
manifest devuri "client_id test-client" "device $AS/evil/device/uri" "key service=imap dom=devuri.example"
manifest devctl "client_id test-client" "device $AS/evil/device/ctl" "key service=imap dom=devctl.example"

# Strangers at the sign-in's loopback port, before the redirect: one
# that says nothing (and stays), one that sends error= with a state of
# its own, one whose request line never ends.
cat > "$D/strangers.py" <<'PYEOF'
import socket, sys, time
port = int(sys.argv[1])
quiet = socket.create_connection(("127.0.0.1", port))
time.sleep(0.3)
s = socket.create_connection(("127.0.0.1", port))
s.sendall(b"GET /?error=access_denied&error_description=a+stranger&state=not-the-state HTTP/1.1\r\nHost: x\r\n\r\n")
s.settimeout(30)
try:
    print("stranger answered:", s.recv(200).split(b"\r\n")[0].decode())
except Exception as e:
    print("stranger not answered:", e)
s.close()
s = socket.create_connection(("127.0.0.1", port))
try:
    s.sendall(b"GET /" + b"a" * 200000)
    s.settimeout(30)
    print("endless line:", "closed" if s.recv(200) == b"" else "answered")
except Exception as e:
    print("endless line: closed (%s)" % type(e).__name__)
s.close()
quiet.close()
PYEOF

# The browser: each sign-in's address followed to its redirect, the
# device code approved
browser() {
    for f in signin deny; do
        for i in $(seq 300); do grep -q '^https://' "$D/$f.out" 2>/dev/null && break; sleep 0.1; done
        url=$(grep -m1 '^https://' "$D/$f.out" 2>/dev/null)
        [[ -n "$url" ]] && curl -s --cacert "$D/testca.pem" -L -o "$D/$f.page" "$url"
    done
    for i in $(seq 300); do grep -q 'enter the code' "$D/device.out" 2>/dev/null && break; sleep 0.1; done
    code=$(sed -n 's/.*enter the code \(.*\)$/\1/p' "$D/device.out" 2>/dev/null)
    sleep 2
    [[ -n "$code" ]] && curl -s --cacert "$D/testca.pem" -o /dev/null "$AS/approve?user_code=$code"
    for i in $(seq 600); do grep -q '^https://' "$D/signin2.out" 2>/dev/null && break; sleep 0.1; done
    url=$(grep -m1 '^https://' "$D/signin2.out" 2>/dev/null)
    lport=$(echo "$url" | sed -n 's/.*redirect_uri=http%3A%2F%2F127\.0\.0\.1%3A\([0-9]*\).*/\1/p')
    [[ -n "$lport" ]] && python3 -I "$D/strangers.py" "$lport" > "$D/strangers.out" 2>&1
    [[ -n "$url" ]] && curl -s --max-time 60 --cacert "$D/testca.pem" -L -o "$D/signin2.page" "$url"
}
browser &
PIDS="$PIDS $!"

A=/mnt/mail/accounts/bob
T=$D/transcript
with_timeout 200 "$EMU" -r"$ROOT" /dis/sh.dis -c "path=(/dis /dis/cmd .)
bind '#U*'$D/certs /lib/certs
bind '#U*'$D/conn /lib/connectors
mount -ac {mntgen} /n
mount -ac {mntgen} /mnt
bind -c '#U*'$D /n/t
auth/factotum

echo '<<< 01 signin >>>'
auth/oauth -n -u alice@example.com mail > /n/t/signin.out >[2=1]
cat /n/t/signin.out
echo '<<< 02 keys >>>'
cat /mnt/factotum/ctl

echo '<<< 03 connect >>>'
mail9p &
sleep 1
echo connect bob 127.0.0.1!$P_IMAP 'smtp=127.0.0.1!$P_SMTP' > /mnt/mail/ctl
cat $A/ctl
ls $A/boxes/INBOX
cat $A/boxes/INBOX/101/subject

echo '<<< 04 compose >>>'
echo 'To: carol@example.org
Subject: Sent with a token

Hi.' > $A/compose
cat $A/compose

echo '<<< 05 reconnect >>>'
echo disconnect bob > /mnt/mail/ctl
sleep 1
echo connect bob 127.0.0.1!$P_IMAP > /mnt/mail/ctl
cat $A/ctl

echo '<<< 11 msg >>>'
/dis/veltro/msg9p.dis >[2] /dev/null
echo register email /dis/veltro/sources/email.dis 'server=127.0.0.1!$P_IMAP' 'smtpserver=127.0.0.1!$P_SMTP' > /mnt/msg/ctl
cat /mnt/msg/status
echo
echo 'email
7.101
Noon works.' > /mnt/msg/draft
echo approve 1 > /mnt/msg/approve
sleep 1

echo '<<< 06 deny >>>'
auth/oauth -n -u alice@example.com deny > /n/t/deny.out >[2=1]
cat /n/t/deny.out

echo '<<< 07 device >>>'
auth/oauth -dn -u alice@example.com dev > /n/t/device.out >[2=1]
cat /n/t/device.out
grep device.example /mnt/factotum/ctl

echo '<<< 08 noid >>>'
auth/oauth -n noid >[2=1]

echo '<<< 09 badkeys >>>'
echo 'key proto=oauth service=x dom=a.example !refresh_token=r tokenurl=https://a.example/t' > /mnt/factotum/ctl
echo 'key proto=oauth service=x dom=b.example client_id=c !refresh_token=r' > /mnt/factotum/ctl
echo 'key proto=oauth service=x dom=c.example client_id=c !refresh_token=r tokenurl=http://c.example/t' > /mnt/factotum/ctl
echo 'key proto=oauth service=x dom=d.example' > /mnt/factotum/ctl
echo 'key proto=oauth service=x dom=e.example !access_token=fixed' > /mnt/factotum/ctl
grep 'e.example' /mnt/factotum/ctl

echo '<<< 14 strangers >>>'
auth/oauth -n -u alice@example.com mail2 > /n/t/signin2.out >[2=1]
cat /n/t/signin2.out
grep second.example /mnt/factotum/ctl

echo '<<< 15 device-answers >>>'
auth/oauth -dn devuri >[2=1]
auth/oauth -dn devctl >[2=1]

echo '<<< 12 smtp-echo >>>'
echo 'delkey proto=oauth service=smtp dom=127.0.0.1' > /mnt/factotum/ctl
echo 'key proto=oauth service=smtp dom=127.0.0.1 user=alice@example.com !access_token=not-smtp-given' > /mnt/factotum/ctl
echo connect eve 127.0.0.1!$P_IMAP 'smtp=127.0.0.1!$P_SMTPE' > /mnt/mail/ctl
echo 'To: carol@example.org
Subject: Not sent

Hi.' > /mnt/mail/accounts/eve/compose
cat /mnt/mail/accounts/eve/compose
echo connect fay 127.0.0.1!$P_IMAP 'smtp=127.0.0.1!$P_SMTPF' > /mnt/mail/ctl
echo 'To: carol@example.org
Subject: Not sent

Hi.' > /mnt/mail/accounts/fay/compose
cat /mnt/mail/accounts/fay/compose
echo disconnect eve > /mnt/mail/ctl
echo disconnect fay > /mnt/mail/ctl

echo '<<< 10 unknown-token >>>'
echo disconnect bob > /mnt/mail/ctl
echo 'delkey proto=oauth service=imap dom=127.0.0.1' > /mnt/factotum/ctl
echo 'key proto=oauth service=imap dom=127.0.0.1 user=alice@example.com !access_token=not-one-given' > /mnt/factotum/ctl
echo connect stale 127.0.0.1!$P_IMAP > /mnt/mail/ctl

echo '<<< 13 imap-echo >>>'
echo connect echo 127.0.0.1!$P_IMAPE > /mnt/mail/ctl

echo '<<< end >>>'
echo halt > /dev/sysctl
" </dev/null >"$T" 2>&1

# A factotum with a key file, against the server's hostile endpoints;
# then another factotum reading the file.
with_timeout 120 "$EMU" -r"$ROOT" /dis/sh.dis -c "path=(/dis /dis/cmd .)
bind '#U*'$D/certs /lib/certs
mount -ac {mntgen} /n
mount -ac {mntgen} /mnt
bind -c '#U*'$D /n/t
auth/factotum -f /n/t/keys.enc -p testpassword123

echo '<<< 20 inject >>>'
echo 'key proto=oauth service=inj dom=inj.example user=u client_id=test-client tokenurl=$AS/evil/nl/token !refresh_token=rt-x' > /mnt/factotum/ctl
getkey 'proto=oauth service=inj dom=inj.example'
echo status: \$status.

echo '<<< 21 redirect >>>'
echo 'key proto=oauth service=red dom=red.example user=u client_id=test-client tokenurl=$AS/evil/redir/token !client_secret=cs-not-for-thieves !refresh_token=rt-not-for-thieves' > /mnt/factotum/ctl
getkey 'proto=oauth service=red dom=red.example'
echo status: \$status.

echo '<<< 22 tokenurl >>>'
echo 'key proto=oauth service=u1 dom=u1.example client_id=c !refresh_token=r tokenurl=http://localhost.evil.example/t' > /mnt/factotum/ctl
echo 'key proto=oauth service=u2 dom=u2.example client_id=c !refresh_token=r tokenurl=http://127.0.0.1.evil.example/t' > /mnt/factotum/ctl
echo 'key proto=oauth service=u3 dom=u3.example client_id=c !refresh_token=r tokenurl=http://127.0.0.1@evil.example/t' > /mnt/factotum/ctl
echo 'key proto=oauth service=u4 dom=u4.example client_id=c !refresh_token=r tokenurl=http://localhost:9/t' > /mnt/factotum/ctl
echo 'key proto=oauth service=u5 dom=u5.example client_id=c !refresh_token=r tokenurl=http://127.0.0.1/t' > /mnt/factotum/ctl
echo 'key proto=oauth service=u6 dom=u6.example client_id=c !refresh_token=r tokenurl=https://as.example/t' > /mnt/factotum/ctl
cat /mnt/factotum/ctl

echo '<<< 23 sync >>>'
echo sync > /mnt/factotum/ctl
echo status: \$status.
echo '<<< end >>>'
echo halt > /dev/sysctl
" </dev/null >"$T.2" 2>&1
with_timeout 60 "$EMU" -r"$ROOT" /dis/sh.dis -c "path=(/dis /dis/cmd .)
mount -ac {mntgen} /n
mount -ac {mntgen} /mnt
bind -c '#U*'$D /n/t
auth/factotum -f /n/t/keys.enc -p testpassword123
echo '<<< 24 reread >>>'
cat /mnt/factotum/ctl
echo '<<< end >>>'
echo halt > /dev/sysctl
" </dev/null >"$T.3" 2>&1
cat "$T.2" "$T.3" | grep -v '<<< end >>>' >> "$T"
echo '<<< end >>>' >> "$T"
grep -q '<<< end >>>' "$T.2" || echo "FAILED-RUN 2" >> "$T"
grep -q '<<< end >>>' "$T.3" || echo "FAILED-RUN 3" >> "$T"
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
absent() {
    if slice "$1" | grep -q -- "$3"; then fail "$1 $2: got: $(slice "$1")"; else pass "$1 $2"; fi
}
logged() {	# log description pattern [count]
    local n; n=$(grep -c -- "$3" "$D/$1.log" 2>/dev/null)
    if [[ "${n:-0}" -ge "${4:-1}" ]]; then pass "$2"; else fail "$2: the server's log: $(cat "$D/$1.log" 2>/dev/null)"; fi
}

grep -q '<<< end >>>' "$T" || fail "the script did not finish: $(tail -5 "$T")"

expect 01 "sign-in: the authorization address printed" "^https://127.0.0.1:$P_AS/authorize?"
expect 01 "sign-in: PKCE S256 asked for" "code_challenge_method=S256"
expect 01 "sign-in: two keys put in factotum" "signed in to mail: 2 key"
logged as "the server took the code with its PKCE verifier" "^token code ok"
logged as "the manifest's parameters sent (access_type=offline)" "access_type=offline"
if grep -q 'Signed in' "$D/signin.page" 2>/dev/null; then pass "01 the browser told it is signed in"; else fail "01 browser page: $(cat "$D/signin.page" 2>/dev/null)"; fi
if [[ "$(slice 02 | grep proto=oauth | grep 'dom=127.0.0.1' | grep -c 'service=imap\|service=smtp')" = 2 ]]; then
    pass "02 proto=oauth keys for IMAP and SMTP"
else
    fail "02 keys: $(slice 02)"
fi
absent 02 "no token listed in factotum's ctl" "at-\|rt-"
expect 03 "IMAP signed in with the token: INBOX selected" "connected.*box=INBOX"
expect 03 "a message read" "^Lunch on Friday$"
logged imap "IMAP: AUTHENTICATE XOAUTH2 as the key's user" "^AUTHENTICATE XOAUTH2 user=alice@example.com"
expect 04 "a message sent over SMTP with the token" "^sent to carol@example.org$"
logged smtp "SMTP: AUTH XOAUTH2 as the key's user" "^AUTH XOAUTH2"
logged smtp "the message arrived" "^data Subject: Sent with a token"
expect 05 "connected again" "connected.*box=INBOX"
logged as "the near-expired token refreshed at each use, the rotated refresh token used next (3 refreshes)" "^token refresh ok" 3
if grep -q 'token refresh refused' "$D/as.log"; then fail "a refresh was refused: $(cat "$D/as.log")"; else pass "no refresh refused (the old refresh token never sent again)"; fi
expect 11 "the message layer's email source connected" "email"
logged imap "the email source signed in with the token too (3 sign-ins in all)" "^AUTHENTICATE XOAUTH2 user=alice@example.com" 3
logged smtp "an approved draft sent with the token (AUTH XOAUTH2)" "^AUTH XOAUTH2" 2
logged smtp "the reply arrived" "^data Subject: Re: Lunch on Friday"
expect 06 "a denied sign-in refused, saying why" "access_denied: the user said no"
absent 06 "no key for the denied sign-in" "key(s) in factotum"
expect 07 "the device sign-in: the code to type" "enter the code"
expect 07 "the device sign-in finished once approved" "signed in to dev: 1 key"
expect 07 "its key in factotum" "dom=device.example"
logged as "the device grant polled while pending" "^token device pending"
expect 08 "a connector with no client_id refused" "has no client_id: give one with -c"
expect 08 "saying what the manifest says to do" "^make a client of your own$"
if [[ "$(slice 09 | grep -c 'write error')" -ge 4 ]]; then pass "09 keys without client_id, tokenurl, with an http token URL or with no token refused"; else fail "09 bad keys: $(slice 09)"; fi
expect 09 "a key with a token that does not expire taken" "dom=e.example"
expect 10 "a token the server does not know refused, with the server's reason" "XOAUTH2 refused.*401"

# the loopback port's strangers
if grep -q 'FAILED-RUN' "$T"; then fail "the second or third emu did not finish: $(tail -5 "$T.2" "$T.3")"; fi
expect 14 "a sign-in finishes though strangers came to its port first" "signed in to mail2: 1 key"
expect 14 "its key in factotum" "dom=second.example"
absent 14 "a stranger's error= with a state of its own does not end the sign-in" "refused"
if grep -q 'stranger answered: HTTP/1.1 400' "$D/strangers.out" 2>/dev/null; then pass "14 the stranger answered 400"; else fail "14 strangers: $(cat "$D/strangers.out" 2>/dev/null)"; fi
if grep -q 'endless line: closed' "$D/strangers.out" 2>/dev/null; then pass "14 a request line with no end hung up on"; else fail "14 strangers: $(cat "$D/strangers.out" 2>/dev/null)"; fi
expect 15 "a device answer with an http address elsewhere refused" "verification_uri: not an https URL"
expect 15 "a device answer with a control character refused" "a control character in the answer"
absent 15 "neither shown to the user" "enter the code"

# XOAUTH2 refusals that say the response back
b64() { printf 'user=alice@example.com\001auth=Bearer %s\001\001' "$1" | base64 | tr -d '\n'; }
IR_SMTP=$(b64 not-smtp-given)
IR_IMAP=$(b64 not-one-given)
expect 12 "SMTP's refusal reported" "XOAUTH2"
[[ "$(slice 12 | grep -c '\[\.\.\.\]')" -ge 2 ]] && pass "12 both SMTP refusals (535, and 334 then 535) redacted" || fail "12 smtp refusals: $(slice 12)"
expect 13 "IMAP's refusal reported" "XOAUTH2 refused.*\[\.\.\.\]"
if grep -qF -e "$IR_SMTP" -e "$IR_IMAP" -e not-smtp-given -e not-one-given "$T"; then
    fail "a refusal's text has the token or its base64: $(grep -F -e "$IR_SMTP" -e "$IR_IMAP" -e not-smtp-given -e not-one-given "$T" | cut -c1-300)"
else
    pass "no refusal has the token, or the base64 it was sent as"
fi
logged imape "the echoing IMAP server was asked" "^AUTHENTICATE XOAUTH2"
logged smtpe "the echoing SMTP server was asked" "^AUTH XOAUTH2"

# the hostile token endpoint
expect 20 "a refresh whose token has a line break refused, naming the field" "control character in access_token"
absent 20 "no token given out" "at-evil"
logged as "the hostile endpoint was asked" "^evil nl"
expect 21 "a token endpoint's 307 not followed" "a redirect, which is not followed"
logged as "the redirecting endpoint was asked" "^evil redir"
if [[ -s "$D/steal.log" ]]; then fail "21 the refresh token was posted to the redirect's address: $(cut -c1-200 "$D/steal.log")"; else pass "21 nothing posted to the redirect's address"; fi
absent 21 "no token from there" "at-from-the-thief"
absent 22 "tokenurl: localhost.evil.example, 127.0.0.1.evil.example and user@ refused" "dom=u[123].example"
[[ "$(slice 22 | grep -c 'dom=u[456].example')" = 3 ]] && pass "22 tokenurl: the loopback by its host, and https, taken" || fail "22 tokenurl: $(slice 22)"
expect 23 "the keys saved" "^status: \.$"
expect 24 "another factotum reads the key file" "dom=inj.example"
absent 24 "and it holds no key of the server's making" "injected\|mallory\|proto=pass"
[[ "$(slice 24 | grep -c 'proto=')" = "$(slice 22 | grep -c 'proto=')" ]] && pass "24 as many keys read as were saved" || fail "24 keys: $(slice 24) / saved: $(slice 22)"

echo ""
echo "Total: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
