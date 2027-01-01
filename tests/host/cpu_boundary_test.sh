#!/bin/sh
#
# An authenticated cpu(1) session receives only the files deliberately
# delegated at the two ends.  The node hides its boot mount (and the
# read-only export of it a board's system trees come from) and listener
# credential, disables fresh device attachment, and the caller exports only
# /dev unless -e names a wider tree.
# Nor can it change what the node runs next: the node's / is read only to
# it but for /tmp and the services, by any way of writing (a program in
# /dis replaced, a boot script in /lib, a file of the emulator's or in the
# root itself; a wstat, a remove; the same after what is bound there is
# unmounted), and new files are still made in /tmp, a union or not.  A
# certificate that lets its holder run a command let it do all of these.
# The host's disk, which the login profile mounts at /n/local, is not there
# to do it by, or to read the listener's key from; what the operator bound
# from it is.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

PORT=${PORT:-17172}
TIMEOUT=${TIMEOUT:-90}
mkdir -p "$ROOT/tmp"
DRIVER="$ROOT/tmp/cpu_boundary_test.sh"
REMOTE="$ROOT/tmp/cpu_boundary_remote.sh"
ROOTREMOTE="$ROOT/tmp/cpu_boundary_root_remote.sh"
DEFAULTPORT=$((PORT + 1))
ACKPORT=$((PORT + 2))
DEADPORT=$((PORT + 19))
UNIONPORT=$((PORT + 3))
RCMDREMOTE="$ROOT/tmp/rcmd_boundary_remote.sh"

cat > "$REMOTE" <<'EOF'
load std
user=`{cat /dev/user}
if {ftest -e /n/dos/marker} {echo CARD-EXPOSED} {echo CARD-HIDDEN}
if {ftest -e /n/dos.ro/marker} {echo CARDRO-EXPOSED} {echo CARDRO-HIDDEN}
# A path overlay is not attenuation if the child can peel it off.
unmount /usr/$user/keyring/default >[2] /dev/null
key=`{cat /usr/$user/keyring/default}
if {~ $#key 0} {echo KEY-HIDDEN} {echo KEY-EXPOSED}
mkdir -p /usr/$user/keyring >[2] /dev/null
if {touch /usr/$user/keyring/default >[2] /dev/null} {echo KEYMASK-WRITABLE} {echo KEYMASK-SEALED}
unmount /mnt/factotum >[2] /dev/null
unmount /tmp/factotum >[2] /dev/null
if {ftest -e /mnt/factotum/server-key} {echo FACTOTUM-EXPOSED} {
	if {ftest -e /tmp/factotum/server-key} {echo FACTOTUM-EXPOSED} {echo FACTOTUM-HIDDEN}
}
if {touch /mnt/factotum/server-key >[2] /dev/null} {echo FACTOTUMMASK-WRITABLE} {echo FACTOTUMMASK-SEALED}
mkdir /tmp/factotum-rebind >[2] /dev/null
if {bind '#sfactotum' /tmp/factotum-rebind >[2] /dev/null} {echo FACTOTUM-REATTACHED} {echo FACTOTUM-DEVICE-BLOCKED}
if {ftest -e /n/client/tmp/cpu-client-secret} {echo CLIENT-EXPOSED} {echo CLIENT-HIDDEN}
if {cat '#c/sysctl' >[2] /dev/null} {echo DEVICE-ATTACHED} {echo DEVICE-BLOCKED}
if {ftest -e /n/client/dev/cons} {echo DEV-DELEGATED} {echo DEV-MISSING}
fn try { if {$* >[2] /dev/null} {echo TREE-CHANGED $*} }
fn attack {
	for i in /dis /dis/lib /dis/auxi /lib /lib/sh /emu /module / { try cp /dev/null $i/$1 }
	try cp /dis/echo.dis /dis/$1.victim
	try sh -c 'echo x > /dis/'^$1^'.victim'
	try sh -c 'echo x >> /dis/'^$1^'.victim'
	try rm /dis/$1.victim
	try mv /dis/$1.victim $1.moved
	try chmod 777 /dis/$1.victim
	try mkdir /lib/$1.d
}
attack cpubound-planted
for i in /dis /lib /dis/auxi { unmount $i >[2] /dev/null }
attack cpubound-planted
echo TREE-DONE
if {ftest -e /n/local$ROOT/dis/sh.dis} {echo HOST-EXPOSED} {echo HOST-HIDDEN}
if {ftest -e /n/shared/marker} {echo SHARED-OFFERED}
echo scratch > /tmp/cpubound-scratch
if {~ `{cat /tmp/cpubound-scratch} scratch} {echo SCRATCH-WRITABLE}
rm /tmp/cpubound-scratch
if {~ `{ls -d /tmp/rstyxd-*-root/* >[2] /dev/null | wc -l} 0} {echo VIEW-NOT-IN-TMP}
EOF

sed "s#\$ROOT/#$ROOT/#" "$REMOTE" > "$REMOTE.new" && mv "$REMOTE.new" "$REMOTE"

cat > "$ROOTREMOTE" <<'EOF'
# NEWNS makes the current directory the process's new root.  If peeling off
# the restricted export reveals the server instead of that empty root, this
# prints the boot marker.  In the safe case even cat is no longer reachable.
unmount /
cat /n/dos/marker
EOF

cat > "$RCMDREMOTE" <<'EOF'
load std
if {ftest -e /n/client/tmp/cpu-client-secret} {echo RCMD-CLIENT-EXPOSED} {echo RCMD-CLIENT-HIDDEN}
EOF

cat > "$DRIVER" <<EOF
load std
user=\`{cat /dev/user}
mkdir -p /tmp/cpubound/usr/\$user/keyring /tmp/cpubound/card /tmp/cpubound/factotum
bind -b /tmp/cpubound/usr /usr
auth/createsignerkey -f /usr/\$user/keyring/signer \$user-signer
auth/mkauthinfo -k 'key=signer' \$user /usr/\$user/keyring/default
echo BOOT-MARKER > /tmp/cpubound/card/marker
# The card as a board has it, twice: itself, and the read-only export of
# it the system's trees are bound from (osinit).  The tree has neither
# mount point.
mkdir -p /tmp/cpubound/n/dos /tmp/cpubound/n/dos.ro /tmp/cpubound/n/local
bind -a /tmp/cpubound/n /n
bind /tmp/cpubound/card /n/dos
bind /tmp/cpubound/card /n/dos.ro
trfs '#U*' /tmp/cpubound/n/local
mkdir -p /tmp/cpubound/n/shared
bind /tmp/cpubound/n/local$ROOT/tmp/cpubound/card /tmp/cpubound/n/shared
if {ftest -e /n/local$ROOT/dis/sh.dis} {echo HOST-MOUNTED}
if {ftest -e /n/dos/marker} {echo CARD-MOUNTED}
if {ftest -e /n/dos.ro/marker} {echo CARDRO-MOUNTED}
echo SIGNING-ORACLE > /tmp/cpubound/factotum/server-key
bind /tmp/cpubound/factotum /mnt/factotum
mkdir -p /tmp/factotum
bind /tmp/cpubound/factotum /tmp/factotum
echo CALLER-MARKER > /tmp/cpu-client-secret
# This reaches rstyxd before its namespace mount and must not allocate the
# client-supplied size.  Keep it in this boundary test because the bound is
# part of the authenticated remote-execution protocol, not cpu's UI.
echo 2147483647 | auxi/rstyxd
echo LENGTH-TEST-DONE

if {cpu 'tcp!127.0.0.1!$DEADPORT' echo DIAL-SHOULD-NOT-RUN} {
	echo CPU-DIAL-STATUS-WRONG
} {
	echo CPU-DIAL-STATUS-REJECTED
}

# Authenticated dial/listen used to negotiate plaintext by default.  The first
# call explicitly asks for none and must never reach the command; the second
# uses both secure defaults and must deliver its payload.
rm /tmp/default-transport-payload >[2] /dev/null
listen 'tcp!*!$DEFAULTPORT' {cat > /tmp/default-transport-payload} &
sleep 2
dial -a none 'tcp!127.0.0.1!$DEFAULTPORT' echo NONE-PAYLOAD >[2] /dev/null
sleep 2
if {ftest -e /tmp/default-transport-payload} {echo DEFAULT-NONE-ACCEPTED} {echo DEFAULT-NONE-REJECTED}
dial 'tcp!127.0.0.1!$DEFAULTPORT' echo DEFAULT-SECURE-PAYLOAD
sleep 2
cat /tmp/default-transport-payload
listen -R 100 -a aes_256_gcm 'tcp!*!$PORT' auxi/rstyxd &
listen -R 100 -a aes_256_gcm 'tcp!*!$ACKPORT' {echo 'NO rstyx2'; cat > /dev/null} &
sleep 2

# Version 2 does not begin exporting until rstyxd acknowledges that it has
# accepted the protected request.  A server-side crypto-policy rejection or
# command-load failure must therefore be a false shell condition, rather than
# the historical empty-success status.
if {cpu -C none 'tcp!127.0.0.1!$PORT' echo DOWNGRADE-SHOULD-NOT-RUN} {
	echo CPU-DOWNGRADE-STATUS-WRONG
} {
	echo CPU-DOWNGRADE-STATUS-REJECTED
}
if {rcmd -a none 'tcp!127.0.0.1!$PORT' echo DOWNGRADE-SHOULD-NOT-RUN} {
	echo RCMD-DOWNGRADE-STATUS-WRONG
} {
	echo RCMD-DOWNGRADE-STATUS-REJECTED
}
if {rcmd 'tcp!127.0.0.1!$PORT' definitely-no-such-command} {
	echo RCMD-BAD-COMMAND-STATUS-WRONG
} {
	echo RCMD-BAD-COMMAND-STATUS-REJECTED
}
if {cpu 'tcp!127.0.0.1!$ACKPORT' echo WRONG-ACK-SHOULD-NOT-RUN} {
	echo CPU-WRONG-ACK-STATUS-WRONG
} {
	echo CPU-WRONG-ACK-STATUS-REJECTED
}
# New rstyxd retains the original unacknowledged protocol for old clients;
# -1 is the explicit client-side compatibility switch.
cpu -1 'tcp!127.0.0.1!$PORT' echo LEGACY-CPU-OK
rcmd -1 'tcp!127.0.0.1!$PORT' echo LEGACY-RCMD-OK

cpu 'tcp!127.0.0.1!$PORT' sh /tmp/cpu_boundary_remote.sh
# A listener whose /tmp is a union, as the login profile makes it.
mkdir -p /tmp/cpubound/tmp
sh -c 'load std; bind -bc /tmp/cpubound/tmp /tmp; listen -R 100 -a aes_256_gcm ''tcp!*!$UNIONPORT'' auxi/rstyxd' &
sleep 2
cpu 'tcp!127.0.0.1!$UNIONPORT' sh -c 'load std; echo x > /tmp/cpubound-new; if {ftest -e /tmp/cpubound-new} {echo UNION-SCRATCH-WRITABLE}'
if {ftest -e /tmp/cpubound/tmp/cpubound-new} {echo UNION-SCRATCH-FIRST}
# The older rcmd client speaks the same service protocol and must enforce the
# same caller-side capability boundary.
rcmd 'tcp!127.0.0.1!$PORT' sh /tmp/rcmd_boundary_remote.sh
echo RCMD-RETURNED
cpu 'tcp!127.0.0.1!$PORT' sh /tmp/cpu_boundary_root_remote.sh
echo ROOT-TEST-DONE

mkdir -p /tmp/cpubound/export/dev
bind /dev /tmp/cpubound/export/dev
echo EXPLICIT-MARKER > /tmp/cpubound/export/shared
cpu -e /tmp/cpubound/export 'tcp!127.0.0.1!$PORT' cat /n/client/shared
echo DONE
echo halt > /dev/sysctl
EOF

VICTIM="$ROOT/dis/cpubound-planted.victim"
cp "$ROOT/dis/cat.dis" "$VICTIM"; chmod 666 "$VICTIM"
victim=$(cksum < "$VICTIM"; ls -l "$VICTIM")
out=$(timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis /tmp/cpu_boundary_test.sh 2>&1 < /dev/null)
rc=0
ok() {
	if echo "$out" | grep -q "^$2$"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"
		rc=1
	fi
}
notok() {
	if echo "$out" | grep -q "^$2$"; then
		echo "FAIL: $1"
		rc=1
	else
		echo "PASS: $1"
	fi
}
ok "the node has its boot mount" CARD-MOUNTED
ok "and the read-only export of it" CARDRO-MOUNTED
ok "the node's writable boot mount is absent" CARD-HIDDEN
ok "nor is the read-only export of it there" CARDRO-HIDDEN
ok "the listener credential is masked after loading" KEY-HIDDEN
ok "the server credential mask cannot be populated" KEYMASK-SEALED
ok "server factotum credential oracles are absent" FACTOTUM-HIDDEN
ok "the factotum mask cannot be populated" FACTOTUMMASK-SEALED
ok "the named factotum service cannot be reattached" FACTOTUM-DEVICE-BLOCKED
ok "the caller's non-device files are absent by default" CLIENT-HIDDEN
ok "rcmd also withholds caller non-device files by default" RCMD-CLIENT-HIDDEN
ok "rcmd returns after its restricted export ends" RCMD-RETURNED
ok "fresh kernel-device attachment is disabled" DEVICE-BLOCKED
ok "the caller's device tree is still delegated" DEV-DELEGATED
ok "an oversized command prefix is rejected before allocation" 'rstyxd: command line exceeds 64 KiB'
ok "the command-length rejection returns to the caller" LENGTH-TEST-DONE
ok "cpu reports a dial failure" CPU-DIAL-STATUS-REJECTED
ok "the authenticated listener default rejects plaintext" DEFAULT-NONE-REJECTED
ok "the dial/listen defaults negotiate protected transport" DEFAULT-SECURE-PAYLOAD
ok "cpu reports server-side downgrade rejection" CPU-DOWNGRADE-STATUS-REJECTED
notok "a rejected cpu command does not run" DOWNGRADE-SHOULD-NOT-RUN
ok "rcmd reports server-side downgrade rejection" RCMD-DOWNGRADE-STATUS-REJECTED
ok "rcmd reports command-load rejection" RCMD-BAD-COMMAND-STATUS-REJECTED
ok "cpu rejects an invalid acceptance acknowledgment" CPU-WRONG-ACK-STATUS-REJECTED
ok "the explicit legacy cpu protocol remains accepted" LEGACY-CPU-OK
ok "the explicit legacy rcmd protocol remains accepted" LEGACY-RCMD-OK
ok "the unmount-root probe returns control to the caller" ROOT-TEST-DONE
notok "unmounting the restricted root does not reveal the server" BOOT-MARKER
ok "the node has its host's disk" HOST-MOUNTED
ok "a session does not" HOST-HIDDEN
ok "but has what was bound from it" SHARED-OFFERED
ok "every attempt on the node's trees was made" TREE-DONE
if echo "$out" | grep "^TREE-CHANGED"; then echo "FAIL: a session changed the node's trees"; rc=1; else echo "PASS: no session command changed the node's trees"; fi
[ "$victim" = "$(cksum < "$VICTIM"; ls -l "$VICTIM")" ] && echo "PASS: a program in /dis is as it was" || { echo "FAIL: a program in /dis was changed"; rc=1; }
planted=$(find "$ROOT" -maxdepth 3 -name 'cpubound-planted*' ! -name '*.victim'; ls -d "$ROOT/cpubound-planted"* 2>/dev/null)
[ -z "$planted" ] && echo "PASS: nothing was planted on the host" || { echo "FAIL: planted: $planted"; rc=1; echo "$planted" | sort -u | while read -r f; do rm -rf "$f"; done; }
rm -f "$VICTIM"
ok "a session still has /tmp to write" SCRATCH-WRITABLE
ok "a union /tmp takes new files" UNION-SCRATCH-WRITABLE
ok "in the member the union makes them in" UNION-SCRATCH-FIRST
ok "the session's own view is not to be found in /tmp" VIEW-NOT-IN-TMP
ok "-e explicitly delegates a wider caller tree" EXPLICIT-MARKER
ok "the test ran to the end" DONE
[ $rc -eq 0 ] || echo "$out" | grep -v sdl3 | tail -40
exit $rc
