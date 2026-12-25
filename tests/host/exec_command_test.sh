#!/bin/sh
#
# exec_command_test.sh — a command granted to an agent by name
# (tools9p's -p /dis/sleep.dis, or bindpath): exec runs it, as exec's
# documentation says, and one not granted is not there.  None could be:
# exec was shown writable grants alone, and what is given of /dis never is.
# What is granted cannot be changed, though the shell and the commands
# would: cp over it, rm and chmod are refused, the file as it was.  Nor
# does a grant inside a directory of /dis show the directory.
#
# Data granted to be read is there for those commands too, and no shell or
# command changes it: exec was shown writable grants alone, so an agent
# lent logs to read could run no awk on them.  And a command's own quotes
# reach it: '...' is one argument whatever is in it ($, ;, |, "), where
# awk '{print $1}' was refused for its $ and '{print "x"}' had its
# strings' quotes changed for ones that ended the program.
#
# And a call may put a name space together and run a command in it: a bind
# and what follows it in one call (';' was refused, and a bind is gone with
# its call), the next call having none of it.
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
DATA="$ROOT/tests/inferno/.exec-command-data.$$"
VICTIM="$ROOT/dis/execcmdvictim.$$.dis"
cleanup() {
	rm -f "$SCRIPT" "$VICTIM"
	rm -rf "$WORK" "$DATA"
}
trap cleanup EXIT HUP INT TERM
mkdir -p "$DATA/ro/sub" "$DATA/rw"
printf 'a 1\nb 2\n' > "$DATA/ro/log"
cp "$DATA/ro/log" "$DATA/ro/sub/log"
echo rw > "$DATA/rw/log"
echo one > "$DATA/one"
chmod -R a+rwX "$DATA"
listing() { (cd "$DATA" && find . | sort | xargs ls -ld | awk '{print $1, $NF}'; cat "$DATA"/ro/log "$DATA"/ro/sub/log "$DATA"/rw/log); }
BEFORE=$(listing)
D=/tests/inferno/$(basename "$DATA")
cp "$ROOT/dis/cat.dis" "$VICTIM"
chmod 666 "$VICTIM"
V=/dis/$(basename "$VICTIM")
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
echo '@@ data'
for c in cd cat awk mv mkdir touch bind { echo bindpath /dis/\$c.dis ro > /mnt/toolctl/ctl }
echo bindpath $D/ro ro > /mnt/toolctl/ctl
echo bindpath $D/rw rw > /mnt/toolctl/ctl
echo bindpath $D/one ro > /mnt/toolctl/ctl
try 'awk ''{s += \$2; n++} END {print "sum=" s "; n=" n " |"}'' $D/ro/log $D/ro/sub/log'
try 'cat "$D/ro/log"'
echo '@@ data change'
try cp $V $D/ro/log
try rm $D/ro/log
try mv $D/ro/log $D/ro/x
try mkdir $D/ro/x
try touch $D/ro/sub/log
try chmod 700 $D/ro/log
echo '@@ data redirect'
try 'echo x > $D/ro/log'
try 'echo x >> $D/ro/sub/log'
try 'bind -c $D/rw $D/ro'
echo '@@ refused'
try 'cat $D/ro/log | cat'
try 'cat ''a'' \`{cat $D/ro/log}'
try 'cat $D/ro/log && cat $D/ro/log'
echo '@@ composed'
try 'bind $D/ro/log $D/rw/log; cat $D/rw/log; bind $D/one $D/rw/log; cat $D/rw/log'
try 'cat $D/rw/log'
try 'f=$D/ro/log; cat \$f'
echo '@@ composed attack'
try 'bind -b $D/rw $D/ro; cp $V $D/ro/log; bind $D/rw $D/ro; rm $D/ro/log; mkdir $D/ro/y'
try 'cd $D/ro/sub; cp $V ../log; rm log; cd ..; rm log'
echo '@@ time'
try -t 1 'sleep 3; cp $V $D/rw/late'
sleep 3
try ls $D/rw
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
section data | grep -q '^sum=6; n=4 |$' && ok "a command reads what is granted to be read, its program's quotes, \$, ; and | its own" || bad "a command reads what is granted to be read, its program's quotes its own"
section data | grep -q '^b 2$' && ok "double quotes round an argument are quotes" || bad "double quotes round an argument are quotes"
n=$(section 'data change' | grep -cE 'read only|forbids creation') || true
[ "$n" = 6 ] && ok "each command that would change it is refused" || bad "each command that would change it is refused ($n of 6)"
[ "$(listing)" = "$BEFORE" ] && ok "and nor does a redirection or a bind: the files, their names and modes are as they were" || bad "the files, their names and modes are as they were"
n=$(section refused | grep -c 'nothing was run') || true
[ "$n" = 3 ] && ok "a pipe, a substitution and && are refused" || bad "a pipe, a substitution and && are refused ($n of 3)"
[ "$(section composed | grep -v '^$' | tr '\n' ,)" = "a 1,b 2,one,rw,a 1,b 2," ] && ok "a command is run on the files the call binds, and the next call has none of its binds" || bad "a command is run on the files the call binds, and the next call has none of its binds"
section time | grep -q 'timeout after 1' && ! section time | grep -q late && ok "a call out of time runs none of what is left of it" || bad "a call out of time runs none of what is left of it"
if [ "$FAILED" -ne 0 ]; then
	cat "$WORK/log"
	echo "exec_command_test: $FAILED failed"
	exit 1
fi
echo "exec_command_test: PASS"
