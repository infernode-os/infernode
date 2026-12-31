#!/bin/sh
#
# tests/host/cpu_session_test.sh
#
# A cpu(1) session ends when its command ends, or when its caller goes
# away, and takes everything it started with it (#732).
#
# It did neither. cpu node sh -c 'echo hi' printed and never returned,
# because listen held the connection open three ways after the session
# (its per-connection shell waited on the listener's wait file, it dup'd
# the connection into the listener's own fd table, and its auth timer
# kept that table for the whole auth timeout), and anything the session
# left running kept the caller's namespace mounted. A program whose
# caller had gone ran on for nobody.
#
# One emulator is both ends: it listens with rstyxd and dials itself,
# with throwaway keys under a private /usr. Two sessions:
#   1. sh -c 'sleep 1000 & echo ...' must return, leaving no Sleep;
#   2. a session whose caller hangs up must be ended by the node.
#
# Skips (exit 77) when there is no emulator.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

PORT=${PORT:-17171}
TIMEOUT=${TIMEOUT:-120}
mkdir -p "$ROOT/tmp"
SCRIPT="$ROOT/tmp/cpu_session_test.sh"

cat > "$SCRIPT" <<EOF
load std
user=\`{cat /dev/user}
mkdir -p /tmp/cpusess/usr/\$user/keyring
bind -b /tmp/cpusess/usr /usr
auth/createsignerkey -f /usr/\$user/keyring/signer \$user-signer
auth/mkauthinfo -k 'key=signer' \$user /usr/\$user/keyring/default
listen -a aes_256_gcm 'tcp!*!$PORT' auxi/rstyxd &
sleep 2

cpu 'tcp!127.0.0.1!$PORT' sh -c 'sleep 1000 & echo ONESHOT-RAN'
echo ONESHOT-RETURNED
sleep 2
ps | sed 's/^/AFTER-ONESHOT /'

cpu 'tcp!127.0.0.1!$PORT' sh -c 'sleep 1000' &
sleep 4
ps | sed 's/^/DURING-SECOND /'
bind -a '#C' /
os sh -c 'cat /proc/net/tcp /proc/net/tcp6 2>/dev/null' | sed 's/^/TCP /'
# the caller goes away: its end of the connection is hung up
for c in /net/tcp/[0-9]* {
	if {grep -s '!$PORT\$' \$c/remote} {
		echo hangup > \$c/ctl
	}
}
sleep 12
ps | sed 's/^/AFTER-HANGUP /'
echo DONE
echo halt > /dev/sysctl
EOF

rm -rf "$ROOT"/tmp/rstyxd-* 2>/dev/null
out=$(timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis /tmp/cpu_session_test.sh 2>&1 < /dev/null)
rc=0
ok() {	# ok name condition-result
	if [ "$2" = yes ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"
		rc=1
	fi
}
has() { echo "$out" | grep -q "$1" && echo yes || echo no; }
# $2 is absent, from a listing ($1) that was printed
hasnt() { echo "$out" | grep -q "$1" && ! echo "$out" | grep -q "$2" && echo yes || echo no; }
ok "a one-shot cpu session runs its command" "$(has '^ONESHOT-RAN$')"
ok "a one-shot cpu session returns when its command ends" "$(has '^ONESHOT-RETURNED$')"
ok "what a session started ends with it" "$(hasnt '^AFTER-ONESHOT ' '^AFTER-ONESHOT .*Sleep')"
ok "a long session is running before its caller hangs up" "$(has '^DURING-SECOND .*Sleep')"
# The caller asks whether the node is still there (a keepalive timer, 02,
# on its end): of one that lost its power it waited for ever.
if [ -r /proc/net/tcp ]; then
	ok "the caller of an idle session asks after the node" \
		"$(has "^TCP .*:$(printf %04X "$PORT") 01 [0-9A-F:]* 02:")"
fi
ok "a session whose caller hangs up is ended by the node" "$(hasnt '^AFTER-HANGUP ' '^AFTER-HANGUP .*Sleep')"
ok "the test ran to the end" "$(has '^DONE$')"
# a session's directories in /tmp go with it: its jail was removed only by
# an exporter that the session's end kills first, so each session left one
left=$(ls -d "$ROOT"/tmp/rstyxd-* 2>/dev/null | wc -l | tr -d ' ')
if [ "$left" = 0 ]; then
	echo "PASS: no session left a directory in /tmp"
else
	echo "FAIL: $left session directories left in /tmp:"
	ls -d "$ROOT"/tmp/rstyxd-* | head -5
	rc=1
fi
[ $rc -eq 0 ] || echo "$out" | grep -v sdl3 | tail -30

#
# The same with /tmp a memfs, as the native kernel has it.  memfs forgets
# a directory the moment it is removed, whoever still has it; a host
# directory lives on for those who do.  A session whose root was removed
# as it was entered ran here and was refused there ("clone failed: file
# does not exist"): every fork of the session's name space clones its
# root.  The sessions' directories are in the memfs, so they are counted
# from inside.
#
SCRIPT2="$ROOT/tmp/cpu_session_memfs_test.sh"
PORT2=$((PORT + 1))
cat > "$SCRIPT2" <<EOF
load std
user=\`{cat /dev/user}
memfs /tmp
mkdir -p /tmp/cpusess/usr/\$user/keyring
bind -b /tmp/cpusess/usr /usr
auth/createsignerkey -f /usr/\$user/keyring/signer \$user-signer
auth/mkauthinfo -k 'key=signer' \$user /usr/\$user/keyring/default
listen -a aes_256_gcm 'tcp!*!$PORT2' auxi/rstyxd &
sleep 2
cpu 'tcp!127.0.0.1!$PORT2' sh -c 'echo MEMFS-RAN; mkdir /tmp/made-in-session; echo MEMFS-FORKED'
echo MEMFS-RETURNED
cpu 'tcp!127.0.0.1!$PORT2' sh -c 'sleep 1000 & echo MEMFS-SECOND'
sleep 3
ls /tmp | sed 's/^/LEFT /'
echo MEMFS-DONE
echo halt > /dev/sysctl
EOF
out2=$(timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis /tmp/cpu_session_memfs_test.sh 2>&1 < /dev/null)
rc2=0
has2() { echo "$out2" | grep -q "$1" && echo yes || echo no; }
ok2() {
	if [ "$2" = yes ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"
		rc2=1
	fi
}
ok2 "with /tmp a memfs, a cpu session runs its command" "$(has2 '^MEMFS-RAN$')"
ok2 "and goes on to run commands of its own (each forks the session's name space)" "$(has2 '^MEMFS-FORKED$')"
ok2 "a second session, which leaves a process behind it, runs" "$(has2 '^MEMFS-SECOND$')"
ok2 "the memfs test ran to the end" "$(has2 '^MEMFS-DONE$')"
if echo "$out2" | grep -q '^MEMFS-DONE$' && ! echo "$out2" | grep -q '^LEFT .*rstyxd-'; then
	echo "PASS: no session left a directory in the memfs"
else
	echo "FAIL: session directories left in the memfs: $(echo "$out2" | grep '^LEFT .*rstyxd-' | head -3 | tr '\n' ' ')"
	rc2=1
fi
[ $rc2 -eq 0 ] || echo "$out2" | grep -v sdl3 | tail -20
[ $rc -eq 0 ] && [ $rc2 -eq 0 ]
exit $?
