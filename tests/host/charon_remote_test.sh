#!/bin/sh
#
# charon_remote_test.sh - an agent's browser on another machine (#1398).
# Two emulators.  B is the browser's: webfs, wm/charon -h, and its
# session exported to holders of a certificate (listen -k, AES-256-GCM).
# A is the agent's: it mounts B's session, posts it as #scharon/fs
# (where tools9p attaches it for the charon tool) and drives it with
# the Veltro tool itself, unchanged: a page read, a form filled in and
# sent, the answer read.  B has no mount of A.
#
# Checks: the tool's results are B's page; the site saw the form as
# set; a password's value does not cross (******** in forms); a mount
# with no certificate, and one from another signer, are refused; B's
# name space holds nothing of A's.  Prints the tool's times through the
# mount beside the same calls made in B.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/wm/charon.dis dis/tests/toolcall.dis dis/veltro/tools/charon.dis dis/listen.dis dis/export.dis dis/post.dis dis/auth/createsignerkey.dis dis/auth/mkauthinfo.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

NAME="charon_remote.$$"
W="$ROOT/tmp/$NAME"		# both emus see it as /tmp/$NAME
T=/tmp/$NAME
mkdir -p "$W" || exit 1
bpid=; apid=; spid=
cleanup() {
	for p in $apid $bpid $spid; do kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM

# two ports of its own: the site's and B's listener (freeport.sh says
# why not ones made from the pid: 39128 was another connection's in CI)
SPORT=$(freeport 2) || exit 1
PORT=$((SPORT + 1))
# The charon tool is not sent to a local address: the site has a name
# of the test's own, which a database given to cs (on the browser's
# machine, whose webfs dials) makes the loopback's.
U="http://testsite:$SPORT"
echo 'ip=127.0.0.1 sys=testsite' > "$W/ndb"
python3 -I "$ROOT/tests/host/charon_remote/site.py" $SPORT "$W/site.log" &
spid=$!

TOOL=/dis/veltro/tools/charon.dis
CALLS="'navigate $U/' 'read title' 'read body' 'read forms' 'read links'"
TIMED="'read title' 'read title' 'read title' 'read title' 'read title' 'read body' 'read body' 'read body' 'read body' 'read body' 'read forms' 'read forms' 'read forms' 'read forms' 'read forms'"

# B: the browser's machine.  The keys are made here and "carried" to A
# (the directory both see); a second signer's certificate is the stranger's.
cat > "$W/b.sh" <<INFERNO
load std
bind -a '#I' /net
ndb/cs -f $T/ndb
user=\`{cat /dev/user}
mkdir -p $T/keys $T/other
auth/createsignerkey -f $T/keys/signer browser-signer
auth/mkauthinfo -k 'key=$T/keys/signer' \$user $T/keys/default
auth/createsignerkey -f $T/other/signer other-signer
auth/mkauthinfo -k 'key=$T/other/signer' \$user $T/other/default
wm/charon -h about:blank >[2] $T/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
listen -k $T/keys/default -a aes_256_gcm tcp!127.0.0.1!$PORT {export /mnt/charon}
ns > $T/b.ns
touch $T/b-ready
while {! ftest -e $T/a-done} {sleep 1}
# the same calls, made here, for the times
/dis/tests/toolcall.dis $TOOL 'navigate $U/' $TIMED > $T/b.out >[2=1]
touch $T/b-done
while {! ftest -e $T/stop} {sleep 1}
INFERNO

# A: the agent's machine.
cat > "$W/a.sh" <<INFERNO
load std
bind -a '#I' /net
ndb/cs
mkdir -p /n/browser /n/none
echo R nokey \`{mount -A tcp!127.0.0.1!$PORT /n/none >[2=1]; ls /n/none/ctl >[2=1]} > $T/a.refused
echo R stranger \`{mount -k $T/other/default -C aes_256_gcm tcp!127.0.0.1!$PORT /n/none >[2=1]; ls /n/none/ctl >[2=1]} >> $T/a.refused
mount -k $T/keys/default -C aes_256_gcm tcp!127.0.0.1!$PORT /n/browser >[2] $T/a.mount.err
post charon /n/browser &
for i in 1 2 3 4 5 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
/dis/tests/toolcall.dis $TOOL $CALLS > $T/a.out >[2=1]
node=\`{grep ' text q' /mnt/charon/forms | sed 's/^[0-9]* ([0-9]*) .*/\1/'}
btn=\`{grep ' submit go' /mnt/charon/forms | sed 's/^[0-9]* ([0-9]*) .*/\1/'}
/dis/tests/toolcall.dis -g $TOOL 'set '^\$node^' opening hours' 'submit 1 '^\$btn 'read title' 'read body' >> $T/a.out >[2=1]
/dis/tests/toolcall.dis $TOOL 'navigate $U/' $TIMED > $T/a.timed >[2=1]
touch $T/a-done
while {! ftest -e $T/stop} {sleep 1}
INFERNO

run() { SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/$1.sh" </dev/null >"$W/$1.log" 2>&1 & }
waitfor() { i=0; while [ ! -e "$W/$1" ] && [ $i -lt "$2" ]; do sleep 1; i=$((i+1)); done; [ -e "$W/$1" ]; }

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }

run b; bpid=$!
waitfor b-ready 60 || { fail "the browser's machine did not come up"; tail -20 "$W/b.log" "$W/charon.err" 2>/dev/null; exit 1; }
run a; apid=$!
waitfor a-done 120 || { fail "the agent's machine did not finish"; tail -20 "$W/a.log" "$W/a.out" "$W/a.mount.err" 2>/dev/null; }
waitfor b-done 60 || fail "the browser's machine did not make its own calls"
touch "$W/stop"

out="$W/a.out"
res() { awk -v n="$1" '$1=="R_CALL" {c++; p = (c==n); next} $1=="R_RET" {p=0} p' "$out"; }

[ "$(res 2)" = "Remote Site" ] && pass "the tool reads the title of a page fetched on the other machine" || fail "title: $(res 2)"
res 3 | grep -q "Open nine to five" && pass "its text" || fail "body: $(res 3 | head -5)"
res 4 | grep -q " text q" && pass "its form" || fail "forms: $(res 4)"
res 4 | grep -q '\*\*\*\*\*\*\*\*' && ! grep -q hunter2 "$out" && pass "a password's value does not cross the mount" || fail "password: $(res 4)"
res 5 | grep -q "$U/about" && pass "its links" || fail "links: $(res 5)"
[ "$(res 8)" = "Results" ] && res 9 | grep -q "You searched for: opening hours" &&
	pass "a field set and the form sent through the mount: the answer read back" || fail "after submit: $(res 8) / $(res 9)"
grep -q "^POST q=opening hours pw=hunter2 /search" "$W/site.log" &&
	pass "the site was sent the form as set, the password the page held with it" || fail "site saw: $(cat "$W/site.log")"

grep -q '^R nokey.*ctl' "$W/a.refused" && ! grep '^R nokey' "$W/a.refused" | grep -qi "does not exist\|fail\|refus\|error\|auth\|hung" &&
	fail "a mount with no certificate was served: $(grep nokey "$W/a.refused")" || pass "a mount with no certificate is refused"
grep '^R stranger' "$W/a.refused" | grep -qi "does not exist\|fail\|refus\|error\|auth\|hung" &&
	pass "a certificate from another signer is refused" || fail "another signer's certificate: $(grep stranger "$W/a.refused")"

if [ -s "$W/b.ns" ] && ! grep -q "/n/browser\|#scharon.*A" "$W/b.ns" && ! grep -q "tcp!127.0.0.1!$PORT.*mount" "$W/b.ns"; then
	pass "the browser's name space has no mount of the agent's machine ($(wc -l < "$W/b.ns") lines)"
else
	fail "b's name space: $(cat "$W/b.ns")"
fi

# times: the tool's own, per call (R_CALL n ms procs)
tm() { awk '$1=="R_CALL" && $2>1 {s+=$3; n++} END {if(n) printf "%d calls, %.1f ms each", n, s/n; else print "none"}' "$1"; }
echo "TIME: the tool on the browser's machine: $(tm "$W/b.out")"
echo "TIME: the tool through the mount (export, AES-256-GCM, post): $(tm "$W/a.timed")"
awk '$1=="R_CALL" && $2==1 {print "TIME: navigate through the mount: " $3 " ms"}' "$W/a.timed"

[ $fails -eq 0 ] && { echo "charon_remote_test: all passed"; exit 0; }
echo "charon_remote_test: $fails failed"
for f in a.log b.log charon.err a.mount.err; do [ -s "$W/$f" ] && { echo "--- $f"; tail -15 "$W/$f"; }; done
exit 1
