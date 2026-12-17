#!/bin/sh
# tests/host/awk_conformance_test.sh — awk (appl/cmd/awk.b) against
# onetrue-awk's answers, under -c1 and -c0.
#
# tests/host/awk/run.py runs each case in the emulator and compares its
# output and exit status with expected/, which onetrue-awk wrote: the
# programs of onetrue-awk's own testdir (tests/host/awk/bwk) and cases of
# our own (tests/host/awk/cases).  A case listed in
# tests/host/awk/known-failures may fail; one that passes while listed
# fails the run, so the list only shrinks.  See tests/host/awk/README.

. "$(dirname "$0")/common.sh"

if [ ! -x "$EMU" ]; then
    echo "SKIP: emulator not built at $EMU"
    exit 77
fi
if [ ! -f "$ROOT/dis/awk.dis" ]; then
    echo "SKIP: dis/awk.dis not built"
    exit 77
fi
if ! command -v python3 >/dev/null 2>&1; then
    echo "SKIP: no python3"
    exit 77
fi

rc=0
for jit in 1 0; do
    echo "=== -c$jit ==="
    python3 "$ROOT/tests/host/awk/run.py" --root "$ROOT" --emu "$EMU" --jit $jit "$@" || rc=1
done
exit $rc
