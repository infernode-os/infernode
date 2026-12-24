#!/bin/sh
#
# vm_handoff_test.sh — a system call by a Prog, with nothing else ready,
# costs the emulator no change of host thread to give the VM up and take
# it back (emu/port/dis.c: release, acquire, idlepark).
#
# The VM's idle proc slept holding the VM, so a Prog back from a system
# call queued for it, woke that proc and was woken by it in turn, and a
# Prog entering one woke it to find nothing to do: three changes of
# thread a call.  A file server in Limbo makes four or five calls a
# request, so a read through one cost a quarter of a millisecond
# whatever its size (memfs read at 21 MB/s, and gefs on disk/crypt's
# file ran at half its speed).  An idle VM is now left free.
#
# Counted, not timed: 3000 writes and 3000 reads of 4K through memfs(4)
# under strace, and the futex calls the emulator made (a thread put to
# sleep, a thread woken).  It was 37 a request; it is 7 (the three procs
# a request passes through each sleep and are woken once).  More than
# 16 fails.  Skips with no strace, or where it may not trace.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v strace >/dev/null 2>&1 || { echo "SKIP: no strace"; exit 77; }
strace -f -c -e trace=futex -o /dev/null true >/dev/null 2>&1 || { echo "SKIP: strace may not trace here"; exit 77; }
cd "$ROOT"
T=tmp/vm_handoff_test.$$
mkdir -p "$T/m"
trap 'rm -rf "$ROOT/$T"' EXIT
failed=0
N=3000
cat > "$T/run.sh" <<EOF
load std
memfs -m 33554432 /tmp/m
zeros 4096 $N > /tmp/m/f
dd -if /tmp/m/f -of /dev/null -bs 4096 -count $N >[2] /tmp/dd.out
echo records \`{sed -n 's/\\+.* records out//p' /tmp/dd.out}
echo halt > /dev/sysctl
EOF
for m in 1 0; do
	out=$(with_timeout 150 strace -f -c -e trace=futex -o "$T/strace.$m" "$EMU" -c$m -r"$ROOT" /dis/sh.dis -c "bind -c /$T /tmp; sh /tmp/run.sh" </dev/null 2>&1 || true)
	printf '%s\n' "$out" | grep -q "^records $N\$" || { echo "FAIL: -c$m: the reads were not made: $out"; failed=1; continue; }
	calls=$(awk '$NF == "futex" {print $4}' "$T/strace.$m")
	[ -n "$calls" ] || { echo "FAIL: -c$m: strace counted no futex calls"; failed=1; continue; }
	per=$(( calls / (2*N) ))
	if [ "$per" -le 16 ]; then
		echo "PASS: -c$m: $per futex calls for a request to a Limbo file server"
	else
		echo "FAIL: -c$m: $per futex calls for a request to a Limbo file server (at most 16)"
		failed=1
	fi
done
exit $failed
