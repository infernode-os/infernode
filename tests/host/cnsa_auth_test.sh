#!/bin/sh
# The key file a connection is authenticated with is CNSA 2.0's, always
# (tests/cnsa_auth_test.b), under -c1 and -c0.
#
# CNSA 2.0's form is the only one: Keyring's auth and auth(2) refuse Ed25519 key
# files, a 2048-bit group and a certificate over SHA-256, each end told
# why (auth(2) before a byte is sent), and CNSA's key files authenticate
# and agree a secret.  (Once a node in the mode took whatever key file
# it was given and signed the exchange over SHA-256.)

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "cnsa_auth_test: SKIP (no emu)"; exit 77; }
[ -f dis/tests/cnsa_auth_test.dis ] || { echo "cnsa_auth_test: SKIP (dis/tests/cnsa_auth_test.dis not built)"; exit 77; }

rc=0
fail() { echo "FAIL: $*"; rc=1; }
pass() { echo "PASS: $*"; }

for mode in -c1 -c0; do
	out=$(with_timeout 120 "$EMU" $mode -r"$ROOT" /dis/sh.dis -c "/tests/cnsa_auth_test.dis -v; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q '^2 passed$' && echo "$out" | grep -q -e '--- PASS: Keyring'; then
		pass "$mode: Keyring's auth and auth(2) take only CNSA's key files"
	else
		fail "$mode: $(echo "$out" | grep -v '^fs:' | grep -e 'FAIL\|SKIP\|Keyring:\|AuthLib:\|passed' | tr '\n' ' ' | cut -c1-600)"
	fi
done
exit $rc
