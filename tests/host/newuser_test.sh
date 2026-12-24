#!/bin/sh
# newuser_test.sh -- newuser(8) copies the skeleton home and none of its
# credentials: a new user was given the skeleton's keys and web sessions.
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
for i in keyring/default secstore/PAK charon/cookies charon/config lib/profile lib/charon/cookies tmp/t {echo $i > $u/$i}
newuser fred
echo status ^ $"status
echo kept `{cd /usr/fred; du -an . | sort}
ls -ld /usr/fred/keyring /usr/fred/secstore
newuser fred
newuser ../x
echo halt > /dev/sysctl' >"$log" 2>&1 </dev/null

fail=0
want() {
	if grep -q -- "$1" "$log"; then echo "PASS: $2"; else echo "FAIL: $2"; fail=1; fi
}
want '^kept charon/config lib/charon/cookies lib/profile$' "all but keys, web sessions and temporary files copied"
want '^d-rwx------.*/usr/fred/keyring$' "keyring is its user's alone"
want '^d-rwx------.*/usr/fred/secstore$' "secstore is its user's alone"
want 'newuser: /usr/fred already exists' "a home there is left alone"
want 'newuser: invalid user name' "a name that is a path refused"
[ "$fail" = 0 ] || cat "$log"
exit $fail
