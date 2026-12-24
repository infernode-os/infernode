#!/bin/sh
#
# tests/host/listen_caller_test.sh
#
# A caller that listen(1) authenticated as a user who is not the host
# owner cannot stop the node's own processes.
#
# listen made the connection's process the caller's (Auth->server) in
# the listener's process group and name space.  A Prog's ctl kills its
# process group (killgrp), and a wstat of it set the mode of every
# Prog's files in its name space (prog(3)): through cpu(1), alice gave
# her connection's process mode 0666, opened the ctl of each of the
# listener's processes and killed them (the service gone for everyone);
# or wrote killgrp to the connection's process, which was in the group
# of the shell that started the listener: the emulator exited.
#
# One emulator is both ends, as cpu_session_test.sh: the host owner
# listens with rstyxd, and dials itself with a certificate that names
# alice.  tests/listen_caller.b is what alice runs.
#
#  - the session is alice's, and no process of hers is in a process
#    group with one of another user's (listen: NEWPGRP|FORKNS)
#  - a wstat widening the mode is refused her on every ctl, and she
#    opens no ctl of another user's (devprog)
#  - after her kill and her killgrp the listener's processes are all
#    there, the shell that started it goes on, and a call is served
#
# Skips (exit 77) when there is no emulator.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in dis/listen.dis dis/cpu.dis dis/auxi/rstyxd.dis dis/tests/listen_caller.dis dis/auth/createsignerkey.dis dis/auth/mkauthinfo.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

TIMEOUT=${TIMEOUT:-150}
PORT=$(freeport)
mkdir -p "$ROOT/tmp"
D=lcall.$$
SCRIPT="$ROOT/tmp/$D.sh"
trap 'rm -rf "$ROOT/tmp/$D" "$SCRIPT"' EXIT

cat > "$SCRIPT" <<EOF
load std
run /tests/inferno/serveon.rc
user=\`{cat /dev/user}
mkdir -p /tmp/$D/usr/\$user/keyring
bind -b /tmp/$D/usr /usr
# rstyxd makes each session's directories in /tmp as its caller: one
# anyone may write, as a node's is
mkdir /tmp/$D/tmp
chmod 777 /tmp/$D/tmp
bind -c /tmp/$D/tmp /tmp
auth/createsignerkey -f /usr/\$user/keyring/signer lcall-signer
auth/mkauthinfo -k 'key=signer' alice /usr/\$user/keyring/default
fn srv { listen -a aes_256_gcm \$1 auxi/rstyxd }
announce $PORT srv
addr=tcp!127.0.0.1!\$port
echo OWNER \$user
# the listener's own processes
listeners=\`{ps | grep ' Listen' | sed 's/^ *([0-9]+) .*/\\1/'}
echo LISTENERS \$#listeners
fn alive { for p in \$listeners { if {ftest -e /prog/\$p/status} { echo \$1 \$p } } }

cpu \$addr tests/listen_caller FIRST
cpu \$addr tests/listen_caller KILL kill
sleep 1
alive ALIVE-AFTER-KILL
cpu \$addr tests/listen_caller KILLGRP killgrp
sleep 1
echo SHELL-WENT-ON
alive ALIVE-AFTER-KILLGRP
cpu \$addr sh -c 'echo STILL-SERVED'
echo DONE
echo halt > /dev/sysctl
auth/mkauthinfo -k 'key=signer' alice /usr/\$user/keyring/default
fn srv { listen -a aes_256_gcm \$1 auxi/rstyxd }
announce $PORT srv
addr=tcp!127.0.0.1!\$port
echo OWNER \$user
# the listener's own processes
listeners=\`{ps | grep ' Listen' | sed 's/^ *([0-9]+) .*/\\1/'}
echo LISTENERS \$#listeners
fn alive { for p in \$listeners { if {ftest -e /prog/\$p/status} { echo \$1 \$p } } }

cpu \$addr tests/listen_caller FIRST
cpu \$addr tests/listen_caller KILL kill
sleep 1
alive ALIVE-AFTER-KILL
cpu \$addr tests/listen_caller KILLGRP killgrp
sleep 1
echo SHELL-WENT-ON
alive ALIVE-AFTER-KILLGRP
cpu \$addr sh -c 'echo STILL-SERVED'
echo DONE
echo halt > /dev/sysctl
EOF

rm -rf "$ROOT"/tmp/rstyxd-* 2>/dev/null
out=$(with_timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis /tmp/$D.sh 2>&1 < /dev/null)
rc=0
ok() {	# ok name yes|no
	if [ "$2" = yes ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"
		rc=1
	fi
}
has() { echo "$out" | grep -q "$1" && echo yes || echo no; }
count() { echo "$out" | grep -c "$1"; }
same() { [ "$1" = "$2" ] && [ "$1" != 0 ] && echo yes || echo no; }

owner=$(echo "$out" | sed -n 's/^OWNER //p')
nlisten=$(echo "$out" | sed -n 's/^LISTENERS //p')
ok "the session is alice's, not the host owner's ($owner)" "$(has '^FIRST CALLER-USER alice$')"
ok "no process of alice's is in a process group with another user's" "$(has '^FIRST CALLER-SHARES-GROUP 0$')"
ok "a wstat opening a ctl to others is refused her on every process" "$(has '^FIRST CALLER-WIDENED 0$')"
ok "she opens no ctl of another user's" "$(has '^FIRST CALLER-OPENED-OTHERS 0$')"
ok "nor on a second call, after the wstats" "$(has '^KILL CALLER-OPENED-OTHERS 0$')"
ok "the listener's processes are all there after her kill ($nlisten)" "$(same "$nlisten" "$(count '^ALIVE-AFTER-KILL ')")"
ok "she wrote killgrp to her own processes" "$(has '^KILLGRP CALLER-KILLGRP$')"
ok "the shell that started the listener went on" "$(has '^SHELL-WENT-ON$')"
ok "the listener's processes are all there after her killgrp" "$(same "$nlisten" "$(count '^ALIVE-AFTER-KILLGRP ')")"
ok "and a call is still served" "$(has '^STILL-SERVED$')"
ok "the session finished" "$(has '^DONE$')"

if [ $rc != 0 ]; then
	echo "--- emulator output ---"
	echo "$out" | tail -40
	exit 1
fi
echo "listen_caller_test: ALL PASS"
