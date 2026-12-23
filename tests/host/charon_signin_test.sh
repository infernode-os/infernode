#!/bin/sh
#
# charon_signin_test.sh - an agent's browser signs in with a password it
# never sees (charon(1)'s signin; the Veltro charon tool's): the key in
# factotum (proto=pass service=web dom=127.0.0.1), the site over TLS
# from a CA made here (tests/host/charon_signin/site.py, which logs what
# it is sent), the session gated, driven by tests/charonsignin.b.
#
# Checks: a page over http, a form sent by GET, one sent to another
# host or another port, a page of another host whose <base href> names
# the key's host (it was taken for that host's and given its password),
# one with two password fields, and a user with no key are not

# filled; filled, the user is shown and the password is in none of the
# session's files (forms, text, url, title, selection, console, errors,
# the field's attrs and text, find), nor in the request the user is
# asked about; sent once approved; a button whose formmethod or
# formaction would send it by GET, to another host or over http refused,
# nothing sent; the form's own button sends it; the tool fills it and
# its read forms has it not.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/wm/charon.dis dis/tests/charonsignin.dis dis/veltro/tools/charon.dis dis/auth/factotum.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
[ -f "$ROOT/dis/tests/slowfactotum.dis" ] || { echo "SKIP: dis/tests/slowfactotum.dis not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }
command -v openssl >/dev/null 2>&1 || { echo "SKIP: no openssl"; exit 77; }

NAME="charon_signin.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W/certs" || exit 1
epid=; spid=; hpid=
cleanup() {
	for p in $epid $spid $hpid; do kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM

# a CA of the test's own, and the site's certificate for 127.0.0.1
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
	-keyout "$W/ca.key" -out "$W/ca.pem" -days 2 -subj "/CN=signin test CA" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
	-keyout "$W/site.key" -out "$W/site.csr" -subj "/CN=127.0.0.1" 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' > "$W/site.ext"
openssl x509 -req -in "$W/site.csr" -CA "$W/ca.pem" -CAkey "$W/ca.key" -CAcreateserial \
	-days 2 -extfile "$W/site.ext" -out "$W/site.pem" 2>/dev/null
openssl x509 -in "$W/ca.pem" -outform der -out "$W/certs/testca.der"
[ -s "$W/certs/testca.der" ] && [ -s "$W/site.pem" ] || { echo "FAIL: openssl made no certificates"; exit 1; }

PORT=$((20000 + ($$ + 11) % 20000))
HPORT=$((PORT + 1))
: > "$W/site.log"
python3 -I "$ROOT/tests/host/charon_signin/site.py" $PORT "$W/site.log" "$W/site.pem" "$W/site.key" &
spid=$!
python3 -I "$ROOT/tests/host/charon_signin/site.py" $HPORT "$W/site.log" &
hpid=$!

cat > "$W/run.sh" <<INFERNO
load std
bind '#U*'$W/certs /lib/certs
bind -a '#I' /net
ndb/cs
auth/factotum
echo 'key proto=pass service=web dom=127.0.0.1 user=alice !password=s3cret-word' > /mnt/factotum/ctl
wm/charon -h about:blank >[2] $T/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
/dis/tests/charonsignin.dis https://127.0.0.1:$PORT http://127.0.0.1:$HPORT $T/site.log > $T/out >[2=1]
touch $T/done
INFERNO

SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/run.sh" </dev/null >"$W/log" 2>&1 &
epid=$!
i=0; while [ ! -e "$W/done" ] && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done

# The page leaves while signin waits for its key: a factotum that
# answers four seconds late, a page that refreshes to another in two.
kill -9 "$epid" 2>/dev/null; wait "$epid" 2>/dev/null
cat > "$W/run2.sh" <<INFERNO
load std
bind '#U*'$W/certs /lib/certs
bind -a '#I' /net
ndb/cs
/dis/tests/slowfactotum.dis 4000 alice s3cret-word
wm/charon -h about:blank >[2] $T/charon2.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
/dis/tests/charonsignin.dis -leave https://127.0.0.1:$PORT > $T/out2 >[2=1]
touch $T/done2
INFERNO
SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/run2.sh" </dev/null >"$W/log2" 2>&1 &
epid=$!
i=0; while [ ! -e "$W/done2" ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done
cat "$W/out2" >> "$W/out" 2>/dev/null
[ -e "$W/done2" ] && grep -q '^DONE' "$W/out2" || { rm -f "$W/done"; echo "FAIL: the page-left driver did not finish"; }

grep -E '^(PASS|FAIL)' "$W/out" 2>/dev/null
if [ -e "$W/done" ] && grep -q '^DONE' "$W/out" && ! grep -q '^FAIL' "$W/out"; then
	echo "charon_signin_test: all passed"
	exit 0
fi
[ -e "$W/done" ] || echo "FAIL: the driver did not finish in 120 s"
echo "charon_signin_test: failed"
for f in out log charon.err log2 charon2.err site.log; do [ -s "$W/$f" ] && { echo "--- $f"; tail -15 "$W/$f"; }; done
exit 1
