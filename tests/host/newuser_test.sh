#!/bin/sh
# newuser_test.sh -- newuser(8) copies the skeleton home and none of its
# credentials: a new user was given the skeleton's keys and web sessions.
# Nor what else of a home in use is its owner's alone: the agent's saved
# conversations (veltro/sessions), the biometric unlock mark
# (lib/biounlock), what web sites stored in the browser
# (lib/charon/store) and what it saved (Downloads); the same names
# deeper in the tree are ordinary files, and copied.
#
# Exit 0 on success, 1 on failure, 77 if emu is not built (skip).

. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "newuser_test: SKIP (no emu)"; exit 77; }

log=$(mktemp)
trap 'rm -f "$log"' EXIT
with_timeout 30 "$EMU" -c0 -r"$ROOT" /dis/sh.dis -c '
load std
memfs /usr
u=/usr/inferno
mkdir -p $u/keyring $u/secstore $u/charon $u/lib/charon $u/tmp
mkdir -p $u/veltro/sessions/s1 $u/lib/charon/store/example.com $u/Downloads $u/lib/veltro-keys $u/camera $u/work/veltro/sessions $u/work/lib
for i in keyring/default secstore/PAK charon/cookies charon/config lib/profile lib/charon/cookies tmp/t {echo $i > $u/$i}
for i in veltro/sessions/last veltro/sessions/s1/context veltro/notes lib/biounlock lib/charon/store/example.com/token lib/charon/settings Downloads/paper.pdf lib/veltro-keys/anthropic camera/snap.png xenith.rescue work/veltro/sessions/x work/lib/biounlock {echo $i > $u/$i}
newuser fred
echo status ^ $"status
echo kept `{cd /usr/fred; du -an . | sort}
ls -ld /usr/fred/keyring /usr/fred/secstore
for i in veltro/sessions lib/charon/store Downloads lib/biounlock lib/veltro-keys camera xenith.rescue {if {ftest -e /usr/fred/$i} {echo copied $i} {echo absent $i}}
newuser fred
newuser ../x
echo halt > /dev/sysctl' >"$log" 2>&1 </dev/null

fail=0
want() {
	if grep -q -- "$1" "$log"; then echo "PASS: $2"; else echo "FAIL: $2"; fail=1; fi
}
want '^kept charon/config lib/charon/cookies lib/charon/settings lib/profile veltro/notes work/lib/biounlock work/veltro/sessions/x$' "all but keys, web sessions, temporary files and the owner's own state copied"
for i in veltro/sessions lib/charon/store Downloads lib/biounlock lib/veltro-keys camera xenith.rescue; do
	want "^absent $i\$" "the skeleton's $i is not the new user's"
done
want '^d-rwx------.*/usr/fred/keyring$' "keyring is its user's alone"
want '^d-rwx------.*/usr/fred/secstore$' "secstore is its user's alone"
want 'newuser: /usr/fred already exists' "a home there is left alone"
want 'newuser: invalid user name' "a name that is a path refused"
[ "$fail" = 0 ] || cat "$log"
exit $fail
