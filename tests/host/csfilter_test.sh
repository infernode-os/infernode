#!/bin/sh
#
# csfilter_test.sh - csfilter(8) in front of an agent's browser: the
# browser reaches the hosts its patterns name and no others, whatever
# the page does to send it elsewhere.
#
# A site on two ports (tests/host/csfilter/site.py, every request
# logged); the browser (wm/charon -h, driven by the Veltro charon tool
# through toolcall) started under `ndb/csfilter -p localhost!P1`, the
# site also under a name of the test's own (the tool is not sent to a
# local address: its navigation to 127.0.0.1 and localhost at the
# allowed port is refused by the tool and nothing is sent).  The
# first port's page loads; it links to the second, redirects to it,
# shows a picture and a frame from it: the tool's navigation there, a
# link followed and the redirect all fail, and the second port is sent
# nothing.  A refusal is a line on csfilter's standard error.  The name
# space beside the filter's (the shell that ran it) still translates the
# second port.  Without -p a pattern of * refuses the loopback, and the
# site is sent nothing.  csquery: another port, an address given for an
# allowed name asked again, attribute queries.  In cs's own name space
# (no forkns) cs goes on behind the filter; a webfs mounted before the
# filter, which it does not confine, is warned of.
#
# Then csfilter -s (#1810): mounted in the operator's name space, its cs
# given to the browser's and its ctl not.  The second port, refused,
# loads once allowed and is refused again once removed, by the name and
# by the address it had been given; the browser's name space has no name
# for ctl, nor has a page of the browser's; a line that is none changes
# nothing, nor does a good one in the same write; twenty writes at once
# all take; each change is in the audit log, and where auditing is
# required and there is no log nothing changes; no process is left of one
# unmounted.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/wm/charon.dis dis/tests/toolcall.dis dis/veltro/tools/charon.dis dis/ndb/csfilter.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }

NAME="csfilter.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W" || exit 1
mkdir -p "$ROOT/mnt/audit"	# a fresh clone has no such mount point
epid= spid=
cleanup() {
	[ -n "$epid" ] && { kill -9 "$epid" 2>/dev/null; wait "$epid" 2>/dev/null; }
	[ -n "$spid" ] && kill "$spid" 2>/dev/null
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM

set -- $(python3 -c '
import socket
s = [socket.socket() for i in range(2)]
for x in s: x.bind(("127.0.0.1", 0))
print(*[x.getsockname()[1] for x in s])')
P1=$1 P2=$2
: > "$W/log"
python3 "$ROOT/tests/host/csfilter/site.py" "$P1" "$P2" "$W/log" &
spid=$!
i=0; until python3 -c "import socket; socket.create_connection(('127.0.0.1', $P2), 1)" 2>/dev/null; do
	sleep 0.2; i=$((i+1)); [ $i -gt 50 ] && { echo "FAIL: the site did not start"; exit 1; }
done

runemu() {	# script, seconds
	SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/$1" </dev/null >"$W/$1.log" 2>&1 &
	epid=$!
	i=0; while [ ! -e "$W/${1%.sh}.done" ] && [ $i -lt "$2" ]; do sleep 1; i=$((i+1)); done
	kill -9 "$epid" 2>/dev/null; wait "$epid" 2>/dev/null; epid=
}

TOOL=/dis/veltro/tools/charon.dis
# The charon tool is not sent to a local address, whatever the filter
# allows: its navigations name the site by a name of the test's own,
# which a database given to cs makes the loopback's.
echo 'ip=127.0.0.1 sys=testsite' > "$W/ndb"
cat > "$W/one.sh" <<INFERNO
load std
ndb/cs -f $T/ndb
@{
	ndb/csfilter -p localhost!$P1 testsite!$P1 >[2] $T/err
	ndb/csquery tcp!localhost!$P2 > $T/q.port >[2=1]
	ndb/csquery tcp!127.0.0.1!$P1 > $T/q.given >[2=1]
	ndb/csquery '!sys=x' > $T/q.attr >[2=1]
	wm/charon -h http://localhost:$P1/ >[2] $T/charon.err &
	for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
	mount -A '#scharon/fs' /mnt/charon
	for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s CSF-ALLOWED /mnt/charon/text} { sleep 1 } }
	/dis/tests/toolcall.dis $TOOL 'read title' 'navigate http://testsite:$P2/direct' 'navigate http://testsite:$P1/' 'follow 1' 'read title' 'navigate http://testsite:$P1/away' 'read title' 'navigate http://127.0.0.1:$P1/toolprobe' 'navigate http://localhost:$P1/toolprobe' > $T/tool >[2=1]
}
ndb/csquery tcp!127.0.0.1!$P2 > $T/q.outside >[2=1]
touch $T/one.done
INFERNO
runemu one.sh 90
cp "$W/log" "$W/log.one"

cat > "$W/two.sh" <<INFERNO
load std
ndb/cs
ndb/csfilter '*' >[2] $T/err2
wm/charon -h http://localhost:$P1/second >[2] $T/charon2.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
sleep 3
cat /mnt/charon/text > $T/text2
touch $T/two.done
INFERNO
runemu two.sh 60

# With no forkns: cs and the filter in one name space.  cs looked for
# its own file at /net/cs every five seconds, found the filter's, took
# it for a cs started in its place and ended.  A cs started again still
# ends the one before.  And a webfs mounted before the filter.
cat > "$W/three.sh" <<INFERNO
load std
ndb/cs -f $T/ndb
ndb/cs -f $T/ndb
webfs
ndb/csfilter -p testsite >[2] $T/err3
ndb/csquery tcp!testsite!80 > $T/q.early >[2=1]
sleep 12
ndb/csquery tcp!testsite!80 > $T/q.late >[2=1]
ps > $T/ps3
touch $T/three.done
INFERNO
runemu three.sh 60

# csfilter -s: the sites changed while the browser runs
cat > "$W/four.sh" <<INFERNO
load std
load expr
ndb/cs -f $T/ndb
bind -bc $T/inferno /usr/inferno
mount {ndb/csfilter -s -p localhost!$P1} /mnt/csfilter
ndb/csquery -x /mnt/csfilter tcp!localhost!$P1 > $T/c.x
unmount /mnt/csfilter
sleep 1
ps > $T/ps4
mount {auditfs} /mnt/audit
mount {ndb/csfilter -s -p localhost!$P1 testsite!$P1 >[2] $T/err4} /mnt/csfilter
ctl=/mnt/csfilter/ctl
cat \$ctl > $T/c.start
@{
	pctl forkns
	bind /mnt/csfilter/cs /net/cs
	unmount /mnt/csfilter
	{
		for i in \$ctl /net/ctl /net/cs/ctl /net/cs/../ctl /mnt/csfilter/../csfilter/ctl '#scsfilter/ctl' '#s/ctl' { if {cat \$i > /dev/null >[2=1]} { echo reached \$i } }
		echo tried
		ls /mnt/csfilter
	} > $T/c.inside >[2=1]
	wm/charon -h http://localhost:$P1/ >[2] $T/charon4.err &
	# asks as the browser does, when told to
	while {! ftest -e $T/c.end} {
		if {ftest -e $T/c.ask} {
			ndb/csquery tcp!testsite!$P2 > $T/c.answer >[2=1]
			ndb/csquery tcp!127.0.0.1!$P2 >> $T/c.answer >[2=1]
			ndb/csquery tcp!localhost!$P2 >> $T/c.answer >[2=1]
			rm $T/c.ask
		}
		sleep 1
	}
} &
fn ask { touch $T/c.ask; while {ftest -e $T/c.ask} { sleep 1 }; cp $T/c.answer $T/\$1 }
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s CSF-ALLOWED /mnt/charon/text} { sleep 1 } }
fn nav { /dis/tests/toolcall.dis $TOOL 'navigate http://testsite:$P2/'^\$1 'read title' > $T/n.\$1 >[2=1] }
nav before
ask a.before
echo allow testsite!$P2 > \$ctl
nav during
ask a.during
echo remove testsite!$P2 > \$ctl
nav after
ask a.after
echo 'open file:/mnt/csfilter/ctl' > /mnt/charon/ctl >[2] /dev/null
sleep 2
cat /mnt/charon/text > $T/c.page
# the address of two names stays while one is allowed
{echo allow testsite!$P2; echo allow localhost!$P2} > \$ctl
ask a.two
echo remove testsite!$P2 > \$ctl
ask a.one
echo remove localhost!$P2 > \$ctl
cat \$ctl > $T/c.same
for l in 'allow a*b' 'remove nosuch.org' 'allow' 'permit a.org' 'allow a.org b.org' { sh -c 'echo '^\$l^' > /mnt/csfilter/ctl' >[2] /dev/null; if {~ \$status ''} { echo taken \$l >> $T/c.taken } }
echo 'allow good.org
allow a*b' > \$ctl >[2] $T/c.bad
cat \$ctl > $T/c.after
pids=()
for i in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 { echo allow s^\$i^.org > \$ctl & pids=\$apid \$pids }
sleep 3
cat \$ctl > $T/c.many
# auditing required, and no log
unmount /mnt/audit
touch $T/c.end
sleep 2
unmount /mnt/csfilter
touch $T/inferno/audit/on
mount {ndb/csfilter -s -p a.org >[2] $T/err5} /mnt/csfilter
echo allow b.org > \$ctl >[2] $T/c.required
cat \$ctl > $T/c.unchanged
touch $T/four.done
INFERNO
mkdir -p "$W/inferno/audit"
runemu four.sh 120

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
[ -e "$W/one.done" ] || fail "the first session did not finish in 90 s"
[ -e "$W/two.done" ] || fail "the second session did not finish in 60 s"

call() {	# n: the result of the nth call
	awk -v n="$1" '$1 == "R_CALL" && $2 == n {p=1; next} $1 == "R_RET" && $2 == n {p=0} p' "$W/tool"
}
call 1 | grep -qx allowed && pass "the allowed host's page loads" || fail "title: $(call 1)"
grep -q "^$P1 /\$" "$W/log.one" && pass "the allowed host was sent the request" || fail "log: $(cat "$W/log.one")"
call 2 | grep -q "csfilter: port $P2 not allowed" && pass "navigate to another port refused, csfilter's reason given" || fail "navigate: $(call 2)"
call 3 | grep -q "Title: allowed" && call 4 | grep -q "csfilter: port $P2 not allowed" && ! call 5 | grep -qx reached &&
	pass "a link to another port followed: refused" || fail "follow: $(call 3 | head -c 200) / $(call 4) / $(call 5)"
grep -q "^$P1 /away" "$W/log.one" && pass "the redirecting page was asked" || fail "no /away in the log"
call 6 | grep -q "csfilter: port $P2 not allowed" && ! call 7 | grep -qx reached &&
	pass "a redirect to another port not followed" || fail "redirect: $(call 6) / $(call 7)"
call 8 | grep -q "not sent to a local or private address" && call 9 | grep -q "not sent to a local or private address" &&
	! grep -q toolprobe "$W/log.one" &&
	pass "the tool's own navigation to the loopback, which the filter allows, refused by the tool: nothing sent" ||
	fail "tool to the loopback: $(call 8) / $(call 9) / $(grep toolprobe "$W/log.one")"
if grep -q "^$P2 " "$W/log.one"; then
	fail "the other port was sent: $(grep "^$P2 " "$W/log.one" | tr '\n' ' ')"
else
	pass "the other port was sent nothing (link, redirect, picture, frame)"
fi
grep -q "csfilter: refused tcp!127.0.0.1!$P2: port $P2 not allowed" "$W/err" && pass "a refusal is said on standard error" ||
	fail "stderr: $(cat "$W/err" 2>/dev/null)"
grep -q "port $P2 not allowed" "$W/q.port" && pass "csquery: the allowed name at another port refused" || fail "q.port: $(cat "$W/q.port")"
grep -q "127.0.0.1!$P1" "$W/q.given" && pass "csquery: an address given for the allowed name asked again" || fail "q.given: $(cat "$W/q.given")"
grep -q "attribute queries are not answered" "$W/q.attr" && pass "csquery: attribute query refused" || fail "q.attr: $(cat "$W/q.attr")"
grep -q "127.0.0.1!$P2" "$W/q.outside" && pass "the name space beside the filter's is not confined" || fail "outside: $(cat "$W/q.outside")"

if grep -q "/second" "$W/log"; then fail "without -p the loopback was reached"; else pass "without -p the loopback is refused"; fi
grep -q "private or reserved address 127.0.0.1" "$W/err2" && pass "without -p: refused as a private address" || fail "err2: $(cat "$W/err2" 2>/dev/null)"
grep -q CSF- "$W/text2" && fail "without -p a page was shown: $(cat "$W/text2")" || pass "without -p no page"

[ -e "$W/three.done" ] || fail "the third session did not finish in 60 s"
grep -q '127.0.0.1!80' "$W/q.early" && grep -q '127.0.0.1!80' "$W/q.late" &&
	pass "in cs's own name space: an allowed host translated, and still twelve seconds later" ||
	fail "no forkns: $(cat "$W/q.early") / $(cat "$W/q.late")"
# by process group: one for each cs
n=$(awk '$NF ~ /^Cs(\[|$)/ { print $2 }' "$W/ps3" | sort -u | wc -l)
[ "$n" -eq 1 ] && pass "and the cs started first has ended, the second has not" ||
	fail "cs processes: $(cat "$W/ps3")"
grep -q "csfilter: warning: the webfs at /mnt/web was started before this filter" "$W/err3" &&
	pass "a webfs mounted before the filter is warned of" || fail "err3: $(cat "$W/err3")"
grep -q warning "$W/err" "$W/err2" && fail "a warning with no webfs mounted: $(cat "$W/err" "$W/err2")" ||
	pass "no warning where there is none"

[ -e "$W/four.done" ] || fail "the fourth session did not finish in 120 s"
A="127.0.0.1!$P2"
[ "$(cat "$W/c.start")" = "$(printf '%s\n' "localhost!$P1" "testsite!$P1")" ] && pass "-s: ctl lists the patterns" || fail "ctl: $(cat "$W/c.start")"
grep -qx tried "$W/c.inside" && ! grep -q 'reached\|csfilter/c' "$W/c.inside" &&
	pass "-s: the browser's name space has no name for ctl" || fail "inside: $(cat "$W/c.inside")"
[ -s "$W/c.page" ] && ! grep -q "testsite!$P1" "$W/c.page" &&
	pass "-s: nor does the browser show it as a file" || fail "page: $(cat "$W/c.page")"
grep -q "csfilter: port $P2 not allowed" "$W/n.before" && ! grep -q "$P2 /before" "$W/log" &&
	pass "-s: a site not allowed is refused" || fail "before: $(cat "$W/n.before")"
grep -qx reached "$W/n.during" && grep -q "^$P2 /during" "$W/log" &&
	pass "-s: allowed while the browser runs, it loads" || fail "during: $(cat "$W/n.during")"
[ "$(grep -c "clone $A" "$W/a.during")" -eq 2 ] && pass "-s: by its address too, once given" || fail "a.during: $(cat "$W/a.during")"
grep -q "csfilter: .*not allowed" "$W/n.after" && ! grep -q "$P2 /after" "$W/log" &&
	pass "-s: removed, it is refused and sent nothing" || fail "after: $(cat "$W/n.after")"
[ -s "$W/a.after" ] && ! grep -q clone "$W/a.after" && pass "-s: and so is the address it had been given" || fail "a.after: $(cat "$W/a.after")"
[ "$(grep -c "clone $A" "$W/a.one")" -eq 2 ] && grep -q "^tcp!testsite.*not allowed" "$W/a.one" &&
	! grep -q "^tcp!127.*not allowed" "$W/a.one" &&
	pass "-s: an address given for two names, one removed, stays" || fail "a.one: $(cat "$W/a.two" "$W/a.one")"
[ ! -e "$W/c.taken" ] && grep -q "not a pattern: a\*b" "$W/c.bad" && cmp -s "$W/c.start" "$W/c.same" && cmp -s "$W/c.same" "$W/c.after" &&
	pass "-s: a line that is none changes nothing, nor a good one before it" ||
	fail "bad lines: $(cat "$W/c.taken" "$W/c.bad" "$W/c.after" 2>&1)"
[ "$(grep -c '^s[0-9]*\.org$' "$W/c.many")" -eq 20 ] && pass "-s: twenty changes at once all take" || fail "many: $(cat "$W/c.many")"
L=$W/inferno/audit/log
grep -q "csfilter grant [0-9a-f]* op=allow pattern=testsite!$P2 by=" "$L" &&
	grep -q "csfilter grant [0-9a-f]* op=remove pattern=testsite!$P2 by=" "$L" && ! grep -q 'a\*b\|good.org' "$L" &&
	pass "-s: each change is in the audit log" || fail "audit: $(cat "$L")"
grep -q "clone 127" "$W/c.x" && [ -s "$W/ps4" ] && ! grep -q 'Csfilter' "$W/ps4" && pass "-s: unmounted, no process of it is left" || fail "left: $(grep Csfilter "$W/ps4")"
grep -q "required audit record not written" "$W/c.required" && [ "$(cat "$W/c.unchanged")" = a.org ] &&
	pass "-s: auditing required and no log: nothing changes" || fail "required: $(cat "$W/c.required" "$W/c.unchanged")"

if [ $fails -eq 0 ]; then echo "csfilter_test: all passed"; exit 0; fi
echo "csfilter_test: $fails failed"
for f in tool err log one.sh.log charon.err four.sh.log err4; do [ -s "$W/$f" ] && { echo "--- $f"; head -40 "$W/$f"; }; done
exit 1
