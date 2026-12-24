#!/bin/sh
#
# owner_none_test.sh — a confined call where the host owner's name is none.
#
# A confined process is none (nsconstruct's restrictnsx writes it to
# /dev/user), and none is nobody.  emu's host owner is the host
# account's name: where that is none, a process that is none is the host
# owner.  restrictnsx took "the user is none" to mean "confined already"
# and went on: the call ran with every permission the owner has, and
# nothing said so.  It now compares with /dev/hostowner and refuses to
# start the call, saying why.
#
# tests/owner_none.b renames the host owner of its emulator (a write to
# /dev/hostowner, which is what emu does at start with the account's
# name), so each case is an emulator of its own, which it halts.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "owner_none_test: SKIP (no emu)"; exit 77; }
[ -f "$ROOT/dis/tests/owner_none.dis" ] || { echo "owner_none_test: SKIP (tests not built)"; exit 77; }

fail=0
for mode in -c0 -c1; do
    out=$(with_timeout 60 "$EMU" $mode -r"$ROOT" /dis/sh.dis -c 'tests/owner_none' </dev/null 2>&1)
    if printf '%s\n' "$out" | grep -q '^OK confined as none' && ! printf '%s\n' "$out" | grep -q '^FAIL'; then
        echo "PASS: $mode: with the host owner as it is, a call is confined as none"
    else
        echo "FAIL: $mode: with the host owner as it is:"; printf '%s\n' "$out" | sed 's/^/    /'; fail=1
    fi
    out=$(with_timeout 60 "$EMU" $mode -r"$ROOT" /dis/sh.dis -c 'tests/owner_none none' </dev/null 2>&1)
    if printf '%s\n' "$out" | grep -q '^OK refused where the host owner is none' && ! printf '%s\n' "$out" | grep -q '^FAIL'; then
        echo "PASS: $mode: with the host owner none, the call is refused, saying why"
    else
        echo "FAIL: $mode: with the host owner none:"; printf '%s\n' "$out" | sed 's/^/    /'; fail=1
    fi
done

# the source: the check is made before anything is taken as confined
if awk '/^restrictnsx\(/,/^}/' appl/veltro/nsconstruct.b | grep -q 'ownernone()'; then
    echo "PASS: restrictnsx asks who the host owner is"
else
    echo "FAIL: restrictnsx does not call ownernone"; fail=1
fi

[ $fail = 0 ] && echo "owner_none_test: ALL PASS"
exit $fail
