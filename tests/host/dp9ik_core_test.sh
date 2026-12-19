#!/bin/bash
#
# factotum's 9front authentication (p9any, dp9ik) in a machine's core:
# tests/dp9ik_proto_test.b, factotum against a scripted 9front cpu and
# auth server, run with /lib/sh/core first (tests/host/coreemu).  The
# core leaves /dis/lib/crypt/proto empty; factotum's p9any is the
# exception (legacy(2)) and must still reach 9front, and the test's own
# stand-ins for 9front load dp9ik as 9front has it.  Its emu does not
# exit after the summary, so it is stopped there.
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
. tests/host/common.sh
[ -f dis/tests/dp9ik_proto_test.dis ] || [ -f tests/dp9ik_proto_test.dis ] || { echo "SKIP: dp9ik_proto_test not built"; exit 77; }
real=${COREEMU_REAL:-$EMU}
out=$(mktemp)
trap 'rm -f "$out"' EXIT
COREEMU_REAL=$real "$ROOT/tests/host/coreemu" -c1 -r"$ROOT" /tests/dp9ik_proto_test.dis </dev/null >"$out" 2>&1 &
pid=$!
for _ in $(seq 1 300); do grep -qE '^[0-9]+ passed' "$out" && break; kill -0 $pid 2>/dev/null || break; sleep 1; done
sleep 1; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null
grep -E '^--- (PASS|FAIL)' "$out"
if grep -qE '^[0-9]+ passed' "$out" && ! grep -q -- '--- FAIL' "$out" && grep -q 'PASS: Secret' "$out"; then
	echo "PASS: factotum's dp9ik in the core: $(grep -E '^[0-9]+ passed' "$out")"
	exit 0
fi
echo "FAIL: factotum's dp9ik in the core"; grep -v -e XDG -e sdl3 -e fsqid "$out" | tail -5
exit 1
