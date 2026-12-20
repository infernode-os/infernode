#!/bin/sh
# secstore legacy verifier test (host-side): an account at the first
# version is refused by the current client, which speaks version 6 (and
# 5 only to move an account from 4): its exchange is classical, and a
# recording of a move over it would give the new verifier to whoever
# can later break it.  It used to be moved by its first login.
# Tests: create legacy secstore account -> factotum refuses it, saying
# how it is moved -> the account is as it was, nothing saved
set -e

ROOT="${ROOT:-.}"
. "$(dirname "$0")/common.sh"
# secstored's port, a free one of this test's own (it used a fixed one:
# tests/inferno/serveon.rc moves it on if something has taken it since)
PORT=$(freeport)

if [ ! -x "$EMU" ]; then
    echo "SKIP: emu not found at $EMU"
    exit 0
fi

echo "=== secstore legacy auth compatibility test ==="

rm -rf "$ROOT/tmp/secstore_legacy"

cat > "$ROOT/tmp/secstore_legacy_p1.sh" << 'INFERNO'
load std expr
secport=$1
run /tests/inferno/serveon.rc

echo '--- setup legacy account ---'
auth/secstore-setup -V secstore -k legacypass123 -u legacyuser -s /tmp/secstore_legacy

echo '--- starting secstored ---'
fn secsrv { auth/secstored -d -s /tmp/secstore_legacy -a $1 }
serveon $secport secsrv

echo '--- starting factotum with current client ---'
auth/factotum -d -S tcp!127.0.0.1!$port -P legacypass123 -u legacyuser
sleep 1

echo '--- adding legacy test key ---'
echo 'key proto=pass service=legacy-auth-test user=alice !password=cheshire' > /mnt/factotum/ctl
echo 'sync' > /mnt/factotum/ctl
sleep 2
INFERNO

echo "--- Phase 1: Legacy account + save ---"
P1_OUT=$(timeout 25 "$EMU" -r"$ROOT" -c0 sh /tmp/secstore_legacy_p1.sh $PORT 2>&1 || true)
echo "$P1_OUT"

if [ ! -f "$ROOT/tmp/secstore_legacy/legacyuser/PAK" ]; then
    echo "FAIL: legacy PAK file missing"
    exit 1
fi
# An account at the first version is not moved, and nothing is saved
# to it: the verifier is the first version's still, and factotum says
# what to do.
PAKHDR=$(LC_ALL=C awk 'NR==1{print NF}' "$ROOT/tmp/secstore_legacy/legacyuser/PAK" 2>/dev/null || true)
PAKLINES=$(wc -l < "$ROOT/tmp/secstore_legacy/legacyuser/PAK" | tr -d ' ')
if grep -q secstore6 "$ROOT/tmp/secstore_legacy/legacyuser/PAK" || [ "$PAKLINES" != 1 ]; then
    echo "FAIL: the legacy account was moved by a login over a classical exchange ($PAKLINES lines)"
    exit 1
fi
echo "PASS: the legacy account is not moved"
if ! echo "$P1_OUT" | grep -q "not quantum-resistant"; then
    echo "FAIL: factotum did not say why the account is refused"
    exit 1
fi
echo "PASS: factotum says why, and how the account is moved"
if [ -f "$ROOT/tmp/secstore_legacy/legacyuser/factotum" ]; then
    echo "FAIL: factotum saved keys to an account it did not log in to"
    exit 1
fi
echo "=== PASS: an account at the first version is refused, and nothing saved to it ==="

rm -rf "$ROOT/tmp/secstore_legacy"
rm -f "$ROOT/tmp/secstore_legacy_p1.sh"

echo "secstore_legacy_auth_test: done"
