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
	rm -rf "$WORK"
}
trap cleanup EXIT HUP INT TERM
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
if [ "$FAILED" -ne 0 ]; then
	cat "$WORK/log"
	echo "exec_command_test: $FAILED failed"
	exit 1
fi
echo "exec_command_test: PASS"
