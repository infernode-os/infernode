#!/bin/sh
#
# llmsrv_remote_mount_test.sh — Remote 9P reaches its server where there
# is no /mnt/llm to mount on.
#
# mnt/ is not in the source, so an app built from a checkout (the iPhone's)
# has no /mnt/llm; mount(1) does not make its mount point, and a phone set
# to Remote 9P came up with no agent and nothing said (2026-12-14).  Here
# /mnt is an empty directory, /lib/ndb/llm says remote, and something
# exports a file called new: lib/lucifer/llmsrv.sh must leave it at
# /mnt/llm/new.  The same for the mount lib/sh/profile does.
#
# Usage: tests/host/llmsrv_remote_mount_test.sh [emu]
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
T=tmp/llmsrv_remote_mount_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
mkdir -p "$T/mnt" "$T/srv" "$T/ndb"
echo served > "$T/srv/new"
PORT=$((20000 + $$ % 20000))
printf 'mode=remote\ndial=tcp!127.0.0.1!%s\n' "$PORT" > "$T/ndb/llm"
failed=0

with_timeout 90 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std
bind -a '#I' /net
listen -A 'tcp!127.0.0.1!$PORT' {export /$T/srv &}
bind -c /$T/mnt /mnt
bind /$T/ndb /lib/ndb
sleep 1
run /lib/lucifer/llmsrv.sh
if {ftest -e /mnt/llm/new} {echo R mounted} {echo R absent; ls -ld /mnt/llm; mount -A 'tcp!127.0.0.1!$PORT' /mnt/llm}
echo halt > /dev/sysctl
" </dev/null > "$T/log" 2>&1 || true
if grep -q '^R mounted' "$T/log"; then
	echo "PASS: llmsrv.sh mounts the remote service with no /mnt/llm beforehand"
else
	echo "FAIL: llmsrv.sh left no /mnt/llm/new"; grep -v sdl3_preinit "$T/log" | tail -5; failed=1
fi

# lib/sh/profile's own remote mount: the same line before it
if awk '/llmmode remote/ {r=1} r && /mkdir -p \/mnt\/llm/ {ok=1} r && /mount -[kA]/ {exit} END {exit !ok}' lib/sh/profile; then
	echo "PASS: lib/sh/profile makes /mnt/llm before its remote mount"
else
	echo "FAIL: lib/sh/profile mounts on /mnt/llm without making it"; failed=1
fi
exit $failed
