#!/bin/sh
#
# exec_command_test.sh — a command granted to an agent by name
# (tools9p's -p /dis/sleep.dis, or bindpath): exec runs it, as exec's
# documentation says, and one not granted is not there.  None could be:
# exec was shown writable grants alone, and what is given of /dis never is.
# What is granted cannot be changed, though the shell and the commands
# would: cp over it, rm and chmod are refused, the file as it was.  Nor
# does a grant inside a directory of /dis show the directory.
# Then a line of several: a pipeline's commands are run and each must be
# granted, eight pipelines at once each give their answer, and one that runs
# past its time leaves no process.
# Then redirection: output to a file the call may write, added to it, with
# the errors, from a pipeline and read back with <, each command's status
# kept; one to a folder granted to be read is refused and nothing made.
# Every one failed: the process sh starts to redirect in opened a wait
# file of its own, and /prog is not in the call's name space.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in tools9p.dis tools/exec.dis; do
	[ -f "$ROOT/dis/veltro/$f" ] || { echo "SKIP: dis/veltro/$f not built"; exit 77; }
done
WORK="$(mktemp -d)"
SCRIPT="$ROOT/tests/inferno/.exec-command-test.$$.sh"
VICTIM="$ROOT/dis/execcmdvictim.$$.dis"
cleanup() {
	rm -f "$SCRIPT" "$VICTIM"
	rm -rf "$WORK" "$RO" "$RW"
}
trap cleanup EXIT HUP INT TERM
cp "$ROOT/dis/cat.dis" "$VICTIM"
chmod 666 "$VICTIM"
V=/dis/$(basename "$VICTIM")
RO="$ROOT/usr/execcmdro.$$"
RW="$ROOT/tmp/veltro/execcmdrw.$$"
mkdir -p "$RO" "$RW"
echo kept > "$RO/old"
SUM=$(cksum < "$VICTIM")

cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
fn try {
	echo \$* > /tool/exec/run
	cat /tool/exec/run
	echo
}
/dis/veltro/tools9p.dis -p /dis/sleep.dis read list exec &
sleep 2
echo '@@ sleep'
t0=\`{date -n}
try sleep 2
t1=\`{date -n}
echo took \`{echo \$t1 - \$t0 | calc}
echo '@@ not granted'
try cat /lib/veltro/limits
echo '@@ granted'
echo bindpath $V ro > /mnt/toolctl/ctl
try $V /lib/veltro/limits
for c in cp rm chmod ls { echo bindpath /dis/\$c.dis ro > /mnt/toolctl/ctl }
echo '@@ change'
try cp /dis/sleep.dis $V
try rm $V
try chmod 777 $V
echo '@@ directory'
echo bindpath /dis/ip/ping.dis ro > /mnt/toolctl/ctl
try ls /dis
for c in awk sort uniq sed cat { echo bindpath /dis/\$c.dis ro > /mnt/toolctl/ctl }
fn call { /dis/tests/tool9call.dis exec \$* }
echo '@@ pipeline'
call 'awk ''/^[a-z]/ {print "x" \$1}'' /lib/veltro/limits | sort | uniq | sed 1q'
echo '@@ apostrophe'
call 'awk "BEGIN {print 34, \\"it''s\\"}" | cat'
echo '@@ ungranted'
call 'cat /lib/veltro/limits | wc -l'
echo '@@ sequence'
call 'cat /dev/null; sed 1q /lib/veltro/limits'
echo '@@ at once'
for i in 1 2 3 4 5 6 7 8 { call 'cat /lib/veltro/limits | sort | sort | sed -n ''/^hops/p''' & }
sleep 4
echo '@@ time'
call '-t 2 sleep 60 | sleep 61 | sleep 62'
sleep 1
echo '@@ left'
ps | grep 'Sleep'
echo bindpath /usr/execcmdro.$$ ro > /mnt/toolctl/ctl
echo bindpath /tmp/veltro/execcmdrw.$$ rw > /mnt/toolctl/ctl
W=/tmp/veltro/execcmdrw.$$
echo bindpath /dis/echo.dis ro > /mnt/toolctl/ctl
echo '@@ redirect'
call 'echo hi > '\$W'/a'
call 'cat '\$W'/a'
call 'sed 1q /lib/veltro/limits > '\$W'/b; echo more >> '\$W'/b; cat '\$W'/b'
echo '@@ redirect pipe'
call 'cat < /lib/veltro/limits | sort | sed -n ''/^hops/p'' > '\$W'/c'
call 'cat '\$W'/c'
echo '@@ redirect error'
call 'cat /nosuchfile > '\$W'/d >[2=1]'
call 'cat '\$W'/d'
echo '@@ redirect block'
call '{echo one} > '\$W'/e; cat '\$W'/e'
echo '@@ redirect scope'
call 'x=outer; {x=inner; echo in} > '\$W'/g; echo after \$x \$#*'
echo '@@ redirect blocks'
call '{echo one; echo two} > '\$W'/f'
echo '@@ redirect ro'
call 'echo hi > /usr/execcmdro.$$/new'
call 'echo hi > /usr/execcmdro.$$/old'
echo '@@ end'
echo DRIVER_DONE
EOF
"$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" < /dev/null > "$WORK/log" 2>&1 &
P=$!
i=0
while kill -0 "$P" 2>/dev/null && [ "$i" -lt 60 ] && ! grep -q '^DRIVER_DONE$' "$WORK/log"; do sleep 1; i=$((i + 1)); done
kill -9 "$P" 2>/dev/null || true
wait "$P" 2>/dev/null || true

FAILED=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }
section() { awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$WORK/log"; }
grep -q '^DRIVER_DONE$' "$WORK/log" || bad "the driver finished"
took=$(section sleep | sed -n 's/^took //p')
[ "${took:-0}" -ge 2 ] && ok "a command granted at start runs (sleep waited ${took}s)" || bad "a command granted at start runs"
section 'not granted' | grep -q 'does not exist' && ok "one not granted is not there" || bad "one not granted is not there"
section granted | grep -q '^agents [0-9]' && ok "one granted while it runs is" || bad "one granted while it runs is"
[ -f "$VICTIM" ] && [ "$(cksum < "$VICTIM")" = "$SUM" ] && [ "$(ls -l "$VICTIM" | cut -c1-10)" = "-rw-rw-rw-" ] && ok "a granted command cannot be changed, removed or its mode set" || bad "a granted command cannot be changed, removed or its mode set"
n=$(section change | grep -c 'file system read only') || true
[ "$n" = 3 ] && ok "and each attempt was refused" || bad "and each attempt was refused ($n of 3)"
section directory | grep -q sleep.dis && ok "the commands granted are listed" || bad "the commands granted are listed"
section directory | grep -q '/dis/ip' && bad "a grant inside a directory of /dis does not show it" || ok "a grant inside a directory of /dis does not show it"
section pipeline | grep -q '^xagents$' && ok "a pipeline of four commands, with \$ and \" in quotes" || bad "a pipeline of four commands, with \$ and \" in quotes"
section apostrophe | grep -q "^34 it's$" && ok "an apostrophe inside a \"...\" string" || bad "an apostrophe inside a \"...\" string"
section ungranted | grep -q "wc.*does not exist" && ok "a command not granted is not there in a pipeline either" || bad "a command not granted is not there in a pipeline either"
section sequence | grep -q '^# The limits' && ok "commands with ; between them" || bad "commands with ; between them"
n=$(section 'at once' | grep -c '^hops [0-9]') || true
[ "$n" = 8 ] && ! section 'at once' | grep -q 'still running' && ok "eight pipelines at once" || bad "eight pipelines at once ($n answered)"
section time | grep -q 'process tree terminated' && ok "a pipeline past its time is ended" || bad "a pipeline past its time is ended"
section left | grep -q . && bad "with every command of it" || ok "with every command of it"
section redirect | grep -q '^hi$' && ok "> to a file it may write" || bad "> to a file it may write"
[ "$(section redirect | grep -c '^# The limits\|^more$')" = 2 ] && ok "a command's > and then >>" || bad "a command's > and then >>"
section 'redirect pipe' | grep -q '^hops [0-9]' && ok "a pipeline from < and to >" || bad "a pipeline from < and to >"
[ "$(section 'redirect error' | grep -c 'nosuchfile')" = 1 ] && section 'redirect error' | grep -q '^error:\|exit:' && ok "errors by >[2=1], and the status kept" || bad "errors by >[2=1], and the status kept"
section 'redirect block' | grep -q '^one$' && ok "a command in {} to a file" || bad "a command in {} to a file"
section 'redirect scope' | grep -q '^after inner 0$' && ok "and its variables as they are in any shell after it" || bad "and its variables as they are in any shell after it"
section 'redirect blocks' | grep -q '^error: cannot open wait file' && ok "several in {} with one > refused, as documented" || bad "several in {} with one > refused, as documented"
[ "$(section 'redirect ro' | grep -c 'cannot open .*execcmdro')" = 2 ] && [ ! -e "$RO/new" ] && [ "$(cat "$RO/old")" = kept ] && ok "> to a folder granted to be read refused, the folder as it was" || bad "> to a folder granted to be read refused, the folder as it was"
[ "$(grep -c 'wait file' "$WORK/log")" = 1 ] && ok "and nothing else asked for a wait file" || bad "and nothing else asked for a wait file"
if [ "$FAILED" -ne 0 ]; then
	cat "$WORK/log"
	echo "exec_command_test: $FAILED failed"
	exit 1
fi
echo "exec_command_test: PASS"
