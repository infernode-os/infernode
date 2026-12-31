#!/bin/bash
#
# tests/host/sendmail_test.sh
#
# sendmail -a (smtp(2)'s authopen with no server named) against the fake
# SMTP server of mail9p_imap_test.sh, over TLS under the test's own CA:
# the server is the smtp attribute of /lib/ndb/local, and its certificate
# is checked for that name.  It was checked for the text "$smtp", so
# mail sent to the default server with a password was always refused.
#
# And whom a message goes to: the addresses of its header, however they
# are written, and no other's.  To: and Cc: lines of its text were taken
# too, so a message forwarded went to whoever had been sent it before;
# "Bob <bob@x.org>" was refused, a continued line's addresses and a
# second Cc:'s were left out, an empty To: was an exception, and what
# was not sent was a success.
#
# Run from project root: ./tests/host/sendmail_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
rc=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; rc=1; }

[[ -x "$EMU" ]] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/sendmail.dis dis/lib/smtp.dis dis/auth/factotum.dis tests/fakecs.dis; do
    [[ -f "$ROOT/$f" ]] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null || { echo "SKIP: python3 not found"; exit 77; }
command -v openssl >/dev/null || { echo "SKIP: openssl not found"; exit 77; }

D=$(mktemp -d)
P=
trap '[[ -n "$P" ]] && kill $P 2>/dev/null; rm -rf "$D"' EXIT
cd "$ROOT"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/ca.key" -out "$D/ca.pem" -days 2 -subj "/CN=testca" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/good.key" -out "$D/good.csr" -subj "/CN=good" 2>/dev/null
printf 'subjectAltName=DNS:smtp.test\nbasicConstraints=CA:FALSE\n' > "$D/good.ext"
openssl x509 -req -in "$D/good.csr" -CA "$D/ca.pem" -CAkey "$D/ca.key" \
    -CAcreateserial -days 2 -extfile "$D/good.ext" -out "$D/good.pem" 2>/dev/null
mkdir -p "$D/certs" "$D/site" "$D/other" "$D/none"
openssl x509 -in "$D/ca.pem" -outform der -out "$D/certs/ca.der"
[[ -s "$D/certs/ca.der" && -s "$D/good.pem" ]] ||
    { echo "SKIP: openssl made no certificates"; exit 77; }

python3 -I tests/host/mail9p/fake_smtp.py --mode tls --cert "$D/good.pem" --key "$D/good.key" \
    --log "$D/log" --wire "$D/wire" > "$D/port" 2> "$D/err" &
P=$!
for i in $(seq 50); do [[ -s "$D/port" ]] && break; sleep 0.1; done
S=$(head -1 "$D/port")
[[ -n "$S" ]] || { echo "FAIL: the fake server did not start"; cat "$D/err"; exit 1; }
printf 'infernosite=\n\tsmtp=smtp.test!%s\n' "$S" > "$D/site/local"
printf 'infernosite=\n\tsmtp=other.test!%s\n' "$S" > "$D/other/local"
printf 'infernosite=\n' > "$D/none/local"
printf 'From: updates@example.org\nTo: a@example.org\nSubject: hello\n\nbody\n' > "$D/msg"

try() {	# ndb directory
    : > "$D/log"
    timeout 40 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "bind '#U*'$D/certs /lib/certs
bind '#U*'$D/$1 /lib/ndb
/tests/fakecs.dis 'smtp.test=127.0.0.1' 'other.test=127.0.0.1'
mount -ac {mntgen} /mnt
auth/factotum
echo 'key proto=pass service=smtp user=u !password=x' > /mnt/factotum/ctl
sendmail -a < '#U*'$D/msg
echo halt > /dev/sysctl" < /dev/null > "$D/out" 2>&1
}

try site
if grep -q 'Subject: hello' "$D/log" && ! grep -q sendmail: "$D/out"; then
    pass "sent to the site's smtp, its certificate for that name"
else fail "sent to the site's smtp"; cat "$D/out" "$D/log"; fi
grep -q 'RCPT TO:<a@example.org>' "$D/log" && pass "to its recipient" || fail "to its recipient"
try other
if grep -q 'hostname other.test does not match' "$D/out" && ! grep -q AUTH "$D/log"; then
    pass "a certificate for another name: refused, no password sent"
else fail "a certificate for another name"; cat "$D/out" "$D/log"; fi
try none
if grep -q 'sendmail: smtp open failed' "$D/out" && ! grep -q AUTH "$D/log"; then
    pass "no smtp in ndb: said, nothing sent"
else fail "no smtp in ndb"; cat "$D/out" "$D/log"; fi

# whom each message goes to, and whether sendmail says it went
mkdir "$D/m"
cat > "$D/cases.py" <<'EOF'
import os, random, sys
d = sys.argv[1] + "/"
H = "From: me@x.org\n"
C = []
def w(name, args, want, text):
    C.append((name, want))
    open(d + name, "w").write(text.replace("@S", "Subject: " + name))
    open(d + "run.sh", "a").write(
        "if {sendmail -a %s < '#U*'%s} {echo CASE %s ok} {echo CASE %s failed}\n" % (args, d + name, name, name))
if len(sys.argv) == 2:
    w("forwarded", "", "me@x.org bob@x.org", H + "To: bob@x.org\n@S\n\nFrom: eve@x.org\nTo: al@x.org\nCc: boss@x.org\n\nhi\n")
    w("textto", "bob@x.org", "me@x.org bob@x.org", H + "@S\n\nWrite\nTo: the office\n")
    w("twocc", "", "me@x.org al@x.org bob@x.org cy@x.org", H + "To: bob@x.org\nCc: al@x.org\nCC : cy@x.org\n@S\n\nhi\n")
    w("nofrom", "", "u@home.org bob@x.org", "To: bob@x.org\n@S\n\nhi\n")
    w("noheader", "bob@x.org", "u@home.org bob@x.org", "hello\nTo: x@x.org\n")
    w("emptyto", "", "failed", H + "To: \n@S\n\nhi\n")
    w("both", "al@x.org", "failed", H + "To: bob@x.org\n@S\n\nhi\n")
    w("bcc", "", "failed", H + "To: bob@x.org\nBcc: al@x.org\n@S\n\nhi\n")
    w("unclosed", "", "failed", H + 'To: bob@x.org, "Al <al@x.org>\n@S\n\nhi\n')
    random.seed(1)
    l, want = [], []
    for i in range(300):
        a = "a%03d@x.org" % i
        want.append(a)
        name = random.choice(["Al B", '"B, Al"', '"q \\\\" <no@x.org>, "'.replace("\\\\", "\\"), "Al (at, work)", "", '"(" C'])
        l.append(random.choice([a, a + " (Al, (B) <no@x.org>)", name + " <" + a + ">", name + "<" + a + "> (c)", "(c, d) " + a]))
    s = l[0]
    for x in l[1:]:
        s += random.choice([",", ", ", " ,", ",\n ", ",\n\t", ",\r\n  "]) + x
    w("lists", "", "me@x.org " + " ".join(want), H + "To: " + s + "\n@S\n\nhi\n")
    open(d + "want", "w").write("".join("%s|%s\n" % c for c in C))
else:
    # what the server was sent, by the message's subject
    got, cur, name = {}, None, "noheader"
    for l in open(sys.argv[2]):
        l = l.strip()
        if l.startswith("MAIL FROM:"):
            cur, name = [l[11:-1], []], "noheader"
        elif l.startswith("RCPT TO:"):
            cur[1].append(l[9:-1])
        elif l.startswith("data Subject: "):
            name = l[14:]
        elif l == "QUIT" and cur:
            got[name], cur = " ".join([cur[0]] + sorted(cur[1])), None
    out = open(sys.argv[3]).read()
    for l in open(d + "want"):
        name, want = l.strip().split("|")
        g = got.get(name, "failed")
        said = "failed" if want == "failed" else "ok"
        if g != want:
            print("FAIL: %s: went to %.200s, not %.200s" % (name, g, want))
        elif "CASE %s %s\n" % (name, said) not in out:
            print("FAIL: %s: status not %s" % (name, said))
        else:
            print("PASS: %s: %.60s" % (name, want))
EOF
echo -n u > "$D/user"
python3 -I "$D/cases.py" "$D/m"
: > "$D/log"
timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std
bind '#U*'$D/certs /lib/certs
bind '#U*'$D/site /lib/ndb
bind '#U*'$D/user /dev/user
DOMAIN=home.org
/tests/fakecs.dis 'smtp.test=127.0.0.1'
mount -ac {mntgen} /mnt
auth/factotum
echo 'key proto=pass service=smtp user=u !password=x' > /mnt/factotum/ctl
run '#U*'$D/m/run.sh
echo halt > '#c/sysctl'" < /dev/null > "$D/out" 2>&1
python3 -I "$D/cases.py" "$D/m" "$D/log" "$D/out" > "$D/res" 2>&1 || rc=1
cat "$D/res"
[[ $(grep -c '^PASS' "$D/res") = 10 ]] || { rc=1; grep -v CASE "$D/out"; }
exit $rc
