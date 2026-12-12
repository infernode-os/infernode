#!/bin/sh
#
# Wallet persistence regression test
#
# Replicates the exact user workflow:
#   1. Boot with secstore, login
#   2. Create wallet account
#   3. Verify sync to secstore
#   4. Kill emu (simulate restart)
#   5. Boot again with secstore, login
#   6. Verify wallet account is restored
#
# This test catches the bug where wallet keys were lost across
# emu restarts because factotum had no secstore save-back path.
#
set -e

ROOT="${ROOT:-.}"
. "$(dirname "$0")/common.sh"
# secstored's port, a free one of this test's own (it used a fixed one:
# tests/inferno/serveon.rc moves it on if something has taken it since)
PORT=$(freeport)
PASS="wallettest42"
TESTUSER="testuser-walletpersist"

if [ ! -x "$EMU" ]; then
    echo "SKIP: emu not found at $EMU"
    exit 0
fi

cleanup() {
    rm -rf "$ROOT/usr/inferno/secstore/$TESTUSER" 2>/dev/null || true
}

trap cleanup EXIT INT TERM

# Clean state
sleep 1
# Use a dedicated test user so we never touch the real user's secstore
rm -rf "$ROOT/usr/inferno/secstore/$TESTUSER" 2>/dev/null || true

FAILURES=0
TESTS=0

pass() { TESTS=$((TESTS + 1)); echo "PASS: $1"; }
fail() { TESTS=$((TESTS + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL: $1"; }

check() {
    if echo "$2" | grep -q "$3"; then
        pass "$1"
    else
        fail "$1 (expected '$3')"
        echo "  got: $(echo "$2" | tail -5)"
    fi
}

run_emu() {
    OUTPUT=$(with_timeout "$1" "$EMU" -r"$ROOT" -c0 sh "$2" 2>&1 || true)
    echo "$OUTPUT"
}

echo "=== wallet persistence regression test ==="

# ── Session 1: Create wallet ─────────────────────────────
echo ""
echo "--- session 1: create wallet account ---"

mkdir -p "$ROOT/tmp"
cat > "$ROOT/tmp/persist1.sh" << EOF
load std expr
run /tests/inferno/serveon.rc
bind -a '#I' /net
ndb/cs
fn secsrv { auth/secstored -a \$1 }
serveon $PORT secsrv
auth/secstore-setup -u $TESTUSER -k $PASS
sleep 1
auth/factotum
sleep 1
echo secstore tcp!127.0.0.1!\$port $TESTUSER $PASS > /mnt/factotum/ctl
sleep 1
/dis/veltro/wallet9p.dis &
sleep 3
echo '--- creating wallet ---'
echo 'eth ethereum persist-regtest' > /mnt/wallet/new
cat /mnt/wallet/new
echo '--- address ---'
cat /mnt/wallet/persist-regtest/address
echo '--- factotum keys ---'
cat /mnt/factotum/ctl
echo '--- forcing sync ---'
echo sync > /mnt/factotum/ctl
sleep 3
echo '--- session 1 done ---'
EOF

OUTPUT=$(run_emu 60 /tmp/persist1.sh)
check "wallet created" "$OUTPUT" "0x"
check "key in factotum" "$OUTPUT" "service=wallet-eth-persist-regtest"
check "sync completed" "$OUTPUT" "session 1 done"

# Verify secstore has the data
if [ -f "$ROOT/usr/inferno/secstore/$TESTUSER/factotum" ]; then
    pass "secstore factotum file exists"
else
    fail "secstore factotum file missing"
fi

# Kill everything
sleep 2

# ── Session 2: Verify restoration ────────────────────────
echo ""
echo "--- session 2: verify wallet restored ---"

cat > "$ROOT/tmp/persist2.sh" << EOF
load std expr
run /tests/inferno/serveon.rc
bind -a '#I' /net
ndb/cs
fn secsrv { auth/secstored -a \$1 }
serveon $PORT secsrv
auth/factotum -S tcp!127.0.0.1!\$port -u $TESTUSER -P $PASS
sleep 5
echo '--- factotum keys after reload ---'
cat /mnt/factotum/ctl
echo '--- starting wallet9p ---'
/dis/veltro/wallet9p.dis &
sleep 3
echo '--- accounts ---'
cat /mnt/wallet/accounts
echo '--- address ---'
cat /mnt/wallet/persist-regtest/address
echo '--- session 2 done ---'
EOF

OUTPUT=$(run_emu 60 /tmp/persist2.sh)
check "key survived restart" "$OUTPUT" "service=wallet-eth-persist-regtest"
check "wallet account restored" "$OUTPUT" "persist-regtest"
check "wallet address restored" "$OUTPUT" "0x"

# Kill and clean up

echo ""
echo "=== $TESTS tests, $FAILURES failures ==="
if [ $FAILURES -gt 0 ]; then
    echo "FAIL"
    exit 1
fi
echo "PASS"
