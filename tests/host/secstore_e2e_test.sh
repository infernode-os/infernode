#!/bin/sh
# secstore end-to-end test (host-side)
# Tests: setup account → start server → factotum -S stores key → restart → key persists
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

echo "=== secstore end-to-end test ==="

# Clean up from previous runs
rm -rf "$ROOT/tmp/secstore_e2e"

# Phase 1: Setup account, start server, add key via factotum -S, sync
cat > "$ROOT/tmp/secstore_e2e_p1.sh" << 'INFERNO'
load std expr
secport=$1
run /tests/inferno/serveon.rc

# Create secstore account
echo '--- setup account ---'
auth/secstore-setup -k testpass123 -u testuser -s /tmp/secstore_e2e
echo 'setup status: '$status

# Start secstored
echo '--- starting secstored ---'
fn secsrv { auth/secstored -d -s /tmp/secstore_e2e -a $1 }
serveon $secport secsrv

# Start factotum with -S pointing to local secstored
echo '--- starting factotum with -S ---'
auth/factotum -d -S tcp!127.0.0.1!$port -P testpass123 -u testuser
sleep 1

# Add a key
echo '--- adding test key ---'
echo 'key proto=pass service=secstore-test user=alice !password=wonderland' > /mnt/factotum/ctl
echo 'add status: '$status

# Verify it's in factotum
echo '--- factotum keys ---'
cat /mnt/factotum/ctl

# Sync to secstore
echo '--- syncing ---'
echo 'sync' > /mnt/factotum/ctl
sleep 2

echo '--- phase 1 done ---'
INFERNO

echo "--- Phase 1: Setup + Store ---"
P1_OUT=$(timeout 25 "$EMU" -r"$ROOT" -c0 sh /tmp/secstore_e2e_p1.sh $PORT 2>&1 || true)
echo "$P1_OUT"

# Check that the secstore file was created
if [ -d "$ROOT/tmp/secstore_e2e/testuser" ]; then
    echo "--- secstore user dir exists ---"
    ls -la "$ROOT/tmp/secstore_e2e/testuser/"
    PAKHDR=$(LC_ALL=C awk '{print $1}' "$ROOT/tmp/secstore_e2e/testuser/PAK" 2>/dev/null || true)
    if [ "$PAKHDR" != "secstore6" ]; then
        echo "FAIL: PAK verifier format mismatch (got '$PAKHDR')"
        exit 1
    fi
else
    echo "FAIL: secstore user directory not created"
    exit 1
fi

# Phase 2: Start fresh server + factotum, verify key persisted
cat > "$ROOT/tmp/secstore_e2e_p2.sh" << 'INFERNO'
load std expr
secport=$1
run /tests/inferno/serveon.rc

# Start secstored (account already exists from phase 1)
echo '--- starting secstored ---'
fn secsrv { auth/secstored -d -s /tmp/secstore_e2e -a $1 }
serveon $secport secsrv

# Start factotum with -S — should load keys from secstore
echo '--- starting factotum with -S ---'
auth/factotum -d -S tcp!127.0.0.1!$port -P testpass123 -u testuser
sleep 1

# Check if the key survived
echo '--- factotum keys after reload ---'
cat /mnt/factotum/ctl

echo '--- phase 2 done ---'
INFERNO

echo ""
echo "--- Phase 2: Reload + Verify ---"
P2_OUT=$(timeout 25 "$EMU" -r"$ROOT" -c0 sh /tmp/secstore_e2e_p2.sh $PORT 2>&1 || true)
echo "$P2_OUT"

# Check results
if echo "$P2_OUT" | grep -q "secstore-test"; then
    echo ""
    echo "=== PASS: key survived secstore roundtrip ==="
else
    echo ""
    echo "FAIL: key did not survive secstore roundtrip"
    exit 1
fi

# Cleanup
rm -rf "$ROOT/tmp/secstore_e2e"
rm -f "$ROOT/tmp/secstore_e2e_p1.sh" "$ROOT/tmp/secstore_e2e_p2.sh"

echo "secstore_e2e_test: done"
