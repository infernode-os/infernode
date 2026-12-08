#!/bin/sh
#
# tests/host/draw_bounds_test.sh
#
# Bounds in libdraw and libmemdraw (libdraw/badrect.c, bytesperline.c,
# computil.c, window.c, font.c; libmemdraw/arc.c, icossin2.c, cload.c),
# compiled on the host with tests/host/draw_bounds_helper.c and run
# against stubs: rectangles that overflow refused, a compressed image's
# leading repeat disclosing no uninitialized memory, and the cases
# below. No emulator needed.
#
# `badrect` refuses a zero-width rectangle and coordinates or offsets
# that overflow, and takes an image far down its coordinates;
# `bytesperline` sizes a line of negative coordinates; `icossin2` at the
# least int does not overflow; a zero-angle `memarc` draws nothing;
# `allocscreen` returns no screen once every id is refused; `agefont`
# does not free the display's default subfont; `_twiddlecompressed`
# stays inside its input. Ported from 9front's audit
# (docs/9FRONT-SECURITY-AUDIT.md). Needs the host libraries built; skips
# on a host it does not know.
#

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
tmp=${TMPDIR:-/tmp}/infernode-draw-bounds.$$
trap 'rm -f "$tmp"' EXIT HUP INT TERM

syshost=${SYSHOST:-}
objtype=${OBJTYPE:-}
if [ -z "$syshost" ]; then
	case $(uname -s) in
	Darwin) syshost=MacOSX ;;
	Linux) syshost=Linux ;;
	*) echo "SKIP: unsupported host for draw bounds test"; exit 0 ;;
	esac
fi
if [ -z "$objtype" ]; then
	case $(uname -m) in
	arm64|aarch64) objtype=arm64 ;;
	x86_64|amd64) objtype=amd64 ;;
	*) echo "SKIP: unsupported architecture for draw bounds test"; exit 0 ;;
	esac
fi
case $syshost in
MacOSX) deadstrip=-Wl,-dead_strip ;;
*) deadstrip=-Wl,--gc-sections ;;
esac
platform=$ROOT/$syshost/$objtype
if [ ! -f "$platform/include/lib9.h" ] || [ ! -f "$platform/lib/lib9.a" ]; then
	echo "FAIL: build the host libraries before draw_bounds_test.sh" >&2
	exit 1
fi

${CC:-cc} -ffunction-sections -fdata-sections "$deadstrip" \
	-I"$platform/include" -I"$ROOT/include" \
	"$ROOT/tests/host/draw_bounds_helper.c" \
	"$ROOT/libdraw/badrect.c" \
	"$ROOT/libdraw/bytesperline.c" \
	"$ROOT/libdraw/computil.c" \
	"$ROOT/libdraw/window.c" \
	"$ROOT/libdraw/font.c" \
	"$ROOT/libmemdraw/icossin2.c" \
	"$ROOT/libmemdraw/arc.c" \
	"$ROOT/libmemdraw/cload.c" \
	"$platform/lib/libdraw.a" \
	"$platform/lib/lib9.a" \
	-o "$tmp"
"$tmp"
