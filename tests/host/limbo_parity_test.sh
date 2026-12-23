#!/bin/sh
#
# tests/host/limbo_parity_test.sh
#
# InferNode builds itself: every source of the tree that the compiler
# in C (limbo/) compiles, the compiler in Limbo (/dis/limbo.dis),
# running inside InferNode, compiles too, to the same module byte for
# byte. The two are kept in step by hand, and were not: the one in
# Limbo refused 50 sources (Charon's layout, style and browser, the
# JavaScript engine and lucifer among them), 47 for want of "cyclic" on a
# reference through an array, which the one in C has not asked since
# 2017, and 3 for \U; and for six weeks it dropped the call in
# f() ** 0. Nothing in CI would have said so.
#
# A source the C compiler does not compile is not the test's (most are
# pieces other sources include). PARITY_JOBS emulators at once (default
# the processors, at most 6); arguments name sources to try alone.
#
# Skips (exit 77) with no emulator, native limbo, /dis/limbo.dis or
# python3.
#
. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -x "$LIMBO" ] || { echo "SKIP: no native limbo at $LIMBO"; exit 77; }
[ -f dis/limbo.dis ] || { echo "SKIP: dis/limbo.dis not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

W=tmp/limbo_parity_test.$$
mkdir -p "$W" || { echo "SKIP: cannot make $ROOT/$W"; exit 77; }
trap 'rm -rf "$ROOT/$W"' EXIT INT TERM

python3 -I tests/host/limbo_parity/parity.py "$ROOT" "$EMU" "$LIMBO" "$W" "$@"
