#!/bin/bash
#
# Build InferNode for macOS, Apple silicon (arm64) or Intel (amd64), SDL3 GUI mode
#
# !!! CRITICAL TODO !!!
# The emu-hosted Limbo compiler (/dis/limbo.dis) produces BROKEN bytecode on ARM64!
# It generates smaller .dis files with invalid opcodes (BADOP errors at runtime).
#
# ALWAYS use the native Limbo compiler for building Limbo modules:
#   ./MacOSX/arm64/bin/limbo -I module -o output.dis source.b
#
# DO NOT use:
#   ./emu/MacOSX/o.emu -r. 'limbo ...'
#
# The hosted limbo.dis needs to be rebuilt for ARM64 compatibility.
# See: appl/cmd/limbo/ and dis/limbo.dis
# !!! END CRITICAL TODO !!!
#

set -e

ROOT="$(cd "$(dirname "$0")" && pwd)"
export ROOT

case $(uname -m) in
x86_64)	OBJTYPE=amd64 ;;
*)	OBJTYPE=arm64 ;;
esac

echo "=== InferNode macOS $OBJTYPE Build (SDL3 GUI) ==="
echo "ROOT=$ROOT"
echo ""

# Check SDL3 is installed
if ! pkg-config --exists sdl3 2>/dev/null; then
    echo "Error: SDL3 not found!"
    echo "Install with: brew install sdl3 sdl3_ttf"
    exit 1
fi

SDL3_VERSION=$(pkg-config --modversion sdl3)
echo "Found SDL3 version: $SDL3_VERSION"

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
echo "GUI Backend: SDL3"
echo ""

# Stamp build version (matches CI workflow)
BUILD_DATE=$(date +%Y%m%d)
SHORT_SHA=$(git -C "$ROOT" rev-parse --short=8 HEAD 2>/dev/null || echo "local")
# Restore version.h however the script ends: set -e stops it at a failed
# mk (or an interrupt), and a restore placed after the build never ran then,
# leaving the stamp in the tree for the next build to stamp a second time.
trap 'git -C "$ROOT" checkout -- "$ROOT/include/version.h" 2>/dev/null || true' EXIT
# Replace any stamp already there rather than add to it, should a tree
# still carry one from an earlier build.
sed -i '' "s|InferNode 0.1\( build [^ ]*\)*|InferNode 0.1 build ${BUILD_DATE}-${SHORT_SHA}|" "$ROOT/include/version.h"
echo "Version: $(grep VERSION "$ROOT/include/version.h")"
echo ""

# Build emulator
cd "$ROOT/emu/MacOSX"

echo "Cleaning previous build..."
mk clean 2>/dev/null || true

echo "Building SDL3 GUI emulator..."
mk GUIBACK=sdl3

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
    echo "Checking SDL3 dependencies..."
    otool -L o.emu | grep -i sdl
    echo ""

    # Copy to InferNode for app bundle (macOS menu shows executable name)
    cp o.emu InferNode
    echo "Copied o.emu -> InferNode (for InferNode.app bundle)"
    echo ""
    echo "Run from terminal (standard dev path):"
    echo "  $ROOT/emu/MacOSX/o.emu -c1 -pheap=1024m -pmain=1024m -pimage=1024m -r$ROOT sh -l /lib/lucifer/boot.sh"
    echo ""
    echo "  stdout/stderr stream to the terminal; Ctrl-C exits."
    echo ""
    echo "To test the .app packaging path (codesign skipped):"
    echo "  $ROOT/build-dev-bundle.sh"
    echo "  open --stdout /tmp/infernode-dev.out --stderr /tmp/infernode-dev.err /tmp/InferNode-dev.app"
else
    echo "Build failed!"
    exit 1
fi
