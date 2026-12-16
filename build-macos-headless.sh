#!/bin/bash
#
# Build InferNode for macOS, Apple silicon (arm64) or Intel (amd64), Headless mode
#

set -e

ROOT="$(cd "$(dirname "$0")" && pwd)"
export ROOT

case $(uname -m) in
x86_64)	OBJTYPE=amd64 ;;
*)	OBJTYPE=arm64 ;;
esac

echo "=== InferNode macOS $OBJTYPE Build (Headless) ==="
echo "ROOT=$ROOT"
echo ""

# Set up environment for macOS
export SYSHOST=MacOSX
export OBJTYPE
export PATH="$ROOT/MacOSX/$OBJTYPE/bin:$PATH"
export AWK=awk
export SHELLNAME=sh

# What a fresh clone lacks, built before the emulator as the Linux
# scripts build it: mk (makemk.sh, once), then the libraries the emulator
# links and the limbo compiler libinterp needs.  Each is an mk install,
# which does nothing when it is up to date.  (A refusal naming mk and
# limbo, the first answer to this, still left libmemdraw, libmemlayer,
# libkeyring and libtk missing, and the emulator's link failing.)
if [[ ! -x "$ROOT/MacOSX/$OBJTYPE/bin/mk" ]]; then
    echo "Bootstrapping mk..."
    (cd "$ROOT" && SYSTARG=MacOSX OBJTYPE=$OBJTYPE ./makemk.sh) || { echo "Error: makemk.sh failed" >&2; exit 1; }
fi
for d in lib9 libbio libmp libsec libmath limbo libinterp libkeyring libdraw libmemdraw libmemlayer libtk; do
    echo "Building $d..."
    (cd "$ROOT/$d" && mk install) || { echo "Error: $d failed to build" >&2; exit 1; }
done

echo "Building for: SYSHOST=$SYSHOST OBJTYPE=$OBJTYPE"
echo "GUI Backend: headless (no display)"
echo ""

# Build emulator
cd "$ROOT/emu/MacOSX"

echo "Cleaning previous build..."
mk clean 2>/dev/null || true

echo "Building headless emulator..."
mk GUIBACK=headless

if [[ -f o.emu ]]; then
    # The Dis bytecode (not tracked: CLAUDE.md), as the Linux scripts and
    # hooks/post-merge build it.  Without it the emulator has no /dis to run.
    for d in appl appl/mpeg appl/veltro tests; do
        echo "Building $d..."
        (cd "$ROOT/$d" && mk install) || echo "WARNING: some modules in $d failed to build"
    done
    echo ""
    echo "=== Build Successful ==="
    ls -lh o.emu
    file o.emu
    echo ""
    echo "Checking for SDL dependencies..."
    otool -L o.emu | grep -i sdl || echo "  ✓ No SDL dependencies (correct for headless)"
    echo ""
    echo "Run from terminal (headless, drops to Inferno shell):"
    echo "  $ROOT/emu/MacOSX/o.emu -c1 -r$ROOT sh -l"
else
    echo "Build failed!"
    exit 1
fi
