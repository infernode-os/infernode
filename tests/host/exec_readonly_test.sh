#!/bin/sh
#
# exec_readonly_test.sh — exec and what an agent is granted to read.  A
# folder of files so granted (one of the tree's, one mounted in /n, a
# host's) is there for exec's commands, which can count and search it where
# it is, and cannot change it by any way of writing: a redirection, a
# program that creates over it, rm, chmod, mkdir, a bind of the scratch on
# it or an unmount of it first.  exec was shown writable grants alone since
# a shell could write through a read-only one; an export refuses that now.
# A service granted to be read (/mnt/x) is still not shown: it is given
# with its control files, and with the rule lifted for it exec wrote its
# ctl and removed it.  read has both.  Nor does a read-only grant inside a
# writable one, or a grant made or taken back while the server runs,
# reach the files.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/veltro/tools9p.dis dis/veltro/tools/exec.dis dis/tests/exec_ro_write_probe.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
WORK="$(mktemp -d)"
SCRIPT="$ROOT/tests/inferno/.exec-readonly-test.$$.sh"
N=execro$$
TREE="$ROOT/usr/$N"
SVC="$ROOT/mnt/$N"
PROBE="$ROOT/dis/$N.dis"
cleanup() {
	rm -f "$SCRIPT" "$PROBE"
	rm -rf "$WORK" "$TREE"
	rmdir "$SVC" 2>/dev/null || true
}
trap cleanup EXIT HUP INT TERM
mkdir -p "$TREE/ro/sub" "$TREE/rw/inner" "$TREE/later" "$SVC"
for f in ro/log ro/sub/log rw/inner/log later/log secret; do printf 'ok ada\nFAILED bob\nFAILED eve\n' > "$TREE/$f"; done
chmod -R a+rwX "$TREE"
cp "$ROOT/dis/tests/exec_ro_write_probe.dis" "$PROBE"
sums() { (cd "$TREE" && find . | sort && cksum ro/log ro/sub/log rw/inner/log later/log && ls -l ro/log); }
SUM=$(sums)

cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
mount -ac {mntgen} /n >[2] /dev/null
memfs /mnt/$N
echo original > /mnt/$N/ctl
memfs /n/$N
{echo FAILED far; echo ok} > /n/$N/log
fn call { /dis/tests/tool9call.dis exec \$1 }
/dis/veltro/tools9p.dis -a 7 -p /usr/$N/ro:ro -p /usr/$N/rw:rw -p /usr/$N/rw/inner:ro -p /mnt/$N:ro -p /n/$N:ro -p /dis/$N.dis -p /dis/awk.dis:ro -p /dis/cat.dis:ro -p /dis/rm.dis:ro -p /dis/ls.dis:ro -p /dis/chmod.dis:ro -p /dis/cp.dis:ro -p /dis/mkdir.dis:ro -p /dis/bind.dis:ro -p /dis/unmount.dis:ro read exec &
sleep 2
echo '@@ read'
call 'awk ''/FAILED/{n++} END{print "count", n}'' /usr/$N/ro/log /usr/$N/ro/sub/log /n/$N/log'
echo '@@ neighbour'
call 'cat /usr/$N/secret'
echo '@@ change'
for d in /usr/$N/ro /n/$N {
	call '$N '^\$d^'/log'
	call '$N '^\$d^'/new'
	call 'cp /dis/cat.dis '^\$d^'/log'
	call 'rm '^\$d^'/log'
	call 'chmod 0 '^\$d^'/log'
	call 'mkdir '^\$d^'/dir'
	call 'bind -bc /tmp/veltro/scratch '^\$d^'; rm '^\$d^'/log'
	call 'unmount '^\$d
	call 'unmount '^\$d^'; $N '^\$d^'/log'
}
echo '@@ far'
cat /n/$N/log; ls /n/$N
echo '@@ service'
call 'ls /mnt'
call 'cat /mnt/$N/ctl'
call '$N /mnt/$N/ctl'
call 'rm /mnt/$N/ctl'
echo '@@ servicefile'
cat /mnt/$N/ctl
echo '@@ readtool'
/dis/tests/tool9call.dis read /mnt/$N/ctl
echo '@@ inner'
call '$N /usr/$N/rw/inner/log'
call 'rm /usr/$N/rw/inner/log'
echo '@@ later'
call 'cat /usr/$N/later/log'
echo bindpath /usr/$N/later ro > /mnt/toolctl/ctl
call 'cat /usr/$N/later/log; $N /usr/$N/later/log'
echo unbindpath /usr/$N/later > /mnt/toolctl/ctl
call 'cat /usr/$N/later/log'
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
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 ($2, not $3)"; fi; }
section() { awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$WORK/log"; }
count() { section "$1" | grep -c "$2" || true; }
grep -q '^DRIVER_DONE$' "$WORK/log" || bad "the driver finished"
is "exec's commands read the folders granted to be read" "$(count read '^count 5$')" 1
is "and not what is beside them" "$(count neighbour 'does not exist')" 1
is "every write to one is refused by its server" "$(count change 'file system read only\|forbids creation')" 16
is "no probe wrote" "$(count change '^WROTE')" 0
is "the files on the host are as they were" "$(sums)" "$SUM"
is "and the mounted tree's" "$(section far | tr '\n' ' ')" "FAILED far ok /n/$N/log "
is "a service granted to be read is not shown to exec" "$(count service 'does not exist')" 4
is "and is as it was" "$(section servicefile)" original
is "read has it" "$(count readtool original)" 1
is "a grant made while it runs is read, and not written" "$(count later '^FAILED bob')$(count later '^DENIED')" 11
is "and gone once taken back" "$(count later 'does not exist')" 2
if [ "$FAILED" -ne 0 ]; then
	cat "$WORK/log"
	echo "exec_readonly_test: $FAILED failed"
	exit 1
fi
echo "exec_readonly_test: PASS"
