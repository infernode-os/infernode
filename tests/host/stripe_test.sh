#!/bin/sh
#
# Stripe fiat backend regression test
#
# Tests:
#   1. Create Stripe account in wallet9p
#   2. Query Stripe balance
#   3. Pay: charge a test customer's saved card, confirmed at Stripe;
#      history records it paid ("pay usd-cents 100 pi_...")
#
# Prerequisites:
#   - STRIPE_TEST_KEY env var set to a Stripe test mode secret key (sk_test_...)
#   - STRIPE_TEST_CUSTOMER and STRIPE_TEST_PM, a test customer and a payment
#     method attached to it; when unset, both are made here with curl (a new
#     customer with Stripe's test Visa, pm_card_visa)
#
set -e

ROOT="${ROOT:-.}"
. "$(dirname "$0")/common.sh"
# secstored's port, a free one of this test's own (it used a fixed one:
# tests/inferno/serveon.rc moves it on if something has taken it since)
PORT=$(freeport)
PASS="stripetest42"

if [ ! -x "$EMU" ]; then
    echo "SKIP: emu not found at $EMU"
    exit 0
fi

if [ -z "$STRIPE_TEST_KEY" ]; then
    echo "SKIP: STRIPE_TEST_KEY not set"
    echo "Set a Stripe test mode key: export STRIPE_TEST_KEY=sk_test_..."
    exit 0
fi

case "$STRIPE_TEST_KEY" in
sk_test_*) ;;
*) echo "FAIL: STRIPE_TEST_KEY is not a test mode key (sk_test_...)"; exit 1 ;;
esac

if [ -z "$STRIPE_TEST_CUSTOMER" ] || [ -z "$STRIPE_TEST_PM" ]; then
    STRIPE_TEST_CUSTOMER=$(curl -s https://api.stripe.com/v1/customers -u "$STRIPE_TEST_KEY:" \
        -d description="InferNode stripe_test.sh" | sed -n 's/^  "id": "\(cus_[A-Za-z0-9]*\)".*/\1/p')
    STRIPE_TEST_PM=$(curl -s https://api.stripe.com/v1/payment_methods/pm_card_visa/attach -u "$STRIPE_TEST_KEY:" \
        -d customer="$STRIPE_TEST_CUSTOMER" | sed -n 's/^  "id": "\(pm_[A-Za-z0-9]*\)".*/\1/p')
    if [ -z "$STRIPE_TEST_CUSTOMER" ] || [ -z "$STRIPE_TEST_PM" ]; then
        echo "FAIL: could not make a test customer and payment method"
        exit 1
    fi
fi
SECRET="$STRIPE_TEST_KEY:$STRIPE_TEST_CUSTOMER:$STRIPE_TEST_PM"
SECRETHEX=$(printf '%s' "$SECRET" | od -An -tx1 | tr -d ' \n')

TESTUSER="testuser-stripe"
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
    OUTPUT=$(timeout "$1" "$EMU" -r"$ROOT" -c0 sh "$2" 2>&1 || true)
    echo "$OUTPUT"
}

echo "=== Stripe fiat backend test ==="

# Clean
sleep 1
rm -rf "$ROOT/usr/inferno/secstore/$TESTUSER" 2>/dev/null || true

mkdir -p "$ROOT/tmp"
cat > "$ROOT/tmp/stripe_test.sh" << EOF
load std expr
run /tests/inferno/serveon.rc
bind -a '#I' /net
ndb/cs
fn secsrv { auth/secstored -a \$1 >[2] /dev/null }
serveon $PORT secsrv
auth/secstore-setup -u $TESTUSER -k $PASS >[2] /dev/null
sleep 1
auth/factotum
sleep 1
echo secstore tcp!127.0.0.1!\$port $TESTUSER $PASS > /mnt/factotum/ctl
sleep 1

# Start wallet9p
/dis/veltro/wallet9p.dis &
sleep 3

# Import Stripe account
echo 'import stripe fiat stripe-test $SECRETHEX' > /mnt/wallet/new
cat /mnt/wallet/new

echo '=== balance ==='
cat /mnt/wallet/stripe-test/balance

echo '=== pay ==='
echo 'budget 1000 1000 USD' > /mnt/wallet/stripe-test/ctl
echo '100 Test payment from InferNode' > /mnt/wallet/stripe-test/pay
pending=\`{cat /mnt/wallet/pending}
echo approve \$pending(1) > /mnt/wallet/ctl
cat /mnt/wallet/stripe-test/history

echo '=== done ==='
EOF

OUTPUT=$(run_emu 60 /tmp/stripe_test.sh)
check "stripe account created" "$OUTPUT" "stripe-test"
check "balance query" "$OUTPUT" "balance"
check "paid: confirmed, succeeded" "$OUTPUT" "pay usd-cents 100 pi_"
check "test completed" "$OUTPUT" "done"

# Clean up
rm -rf "$ROOT/usr/inferno/secstore/$TESTUSER" 2>/dev/null || true

echo ""
echo "=== $TESTS tests, $FAILURES failures ==="
if [ $FAILURES -gt 0 ]; then
    echo "FAIL"
    exit 1
fi
echo "PASS"
