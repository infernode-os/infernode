#!/bin/sh
# secstore legacy verifier compatibility test (host-side)
# Tests: create legacy secstore account -> authenticate with current client -> persist key -> reload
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
# An account at the first version is moved by its first login with a
# current client: the verifier is version 6's, made at the file key's
# cost (PBKDF2-HMAC-SHA-384), and the old one is gone once a version 6
# login has worked (the move's own second step is one).  The account
# used to stay as it was.
PAKHDR=$(LC_ALL=C awk 'NR==1{print $1}' "$ROOT/tmp/secstore_legacy/legacyuser/PAK" 2>/dev/null || true)
PAKLINES=$(wc -l < "$ROOT/tmp/secstore_legacy/legacyuser/PAK" | tr -d ' ')
if [ "$PAKHDR" != "secstore6" ] || [ "$PAKLINES" != 1 ]; then
    echo "FAIL: the legacy account was not moved to version 6 by its login (PAK: $PAKHDR, $PAKLINES lines)"
    exit 1
fi
echo "PASS: the legacy account is at version 6 alone after its first login"

cat > "$ROOT/tmp/secstore_legacy_p2.sh" << 'INFERNO'
load std expr
secport=$1
run /tests/inferno/serveon.rc

echo '--- starting secstored ---'
fn secsrv { auth/secstored -d -s /tmp/secstore_legacy -a $1 }
serveon $secport secsrv

echo '--- starting factotum with current client ---'
auth/factotum -d -S tcp!127.0.0.1!$port -P legacypass123 -u legacyuser
sleep 1

echo '--- factotum keys after reload ---'
cat /mnt/factotum/ctl
INFERNO

echo ""
echo "--- Phase 2: Reload legacy account ---"
P2_OUT=$(timeout 25 "$EMU" -r"$ROOT" -c0 sh /tmp/secstore_legacy_p2.sh $PORT 2>&1 || true)
echo "$P2_OUT"

if echo "$P2_OUT" | grep -q "legacy-auth-test"; then
    echo ""
    echo "=== PASS: the account moved from the first version keeps its keys ==="
else
    echo ""
    echo "FAIL: current client could not reload legacy secstore account"
    exit 1
fi

rm -rf "$ROOT/tmp/secstore_legacy"
rm -f "$ROOT/tmp/secstore_legacy_p1.sh" "$ROOT/tmp/secstore_legacy_p2.sh"

echo "secstore_legacy_auth_test: done"
