#!/bin/sh
#
# tests/host/draw_name_test.sh
#
# The draw device's names and ctl records (port/devdraw.c, through
# emu/port/devdraw.c), compiled on the host into
# tests/host/draw_name_helper.c and run: `drawdelname` frees the removed
# name and compacts the table, and `drawctlformat` writes a 144-byte
# record in exactly 144 bytes. Deleting a name leaked its string, and a
# 144-byte read of a draw ctl file wrote its terminator a byte past the
# buffer (9front 2c81cf76, 4c7f2e78). No emulator needed.
#

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
tmp=${TMPDIR:-/tmp}/infernode-draw-name.$$
trap 'rm -f "$tmp"' EXIT HUP INT TERM

case $(uname -s):$(uname -m) in
Darwin:arm64) platform=$ROOT/MacOSX/arm64; deadstrip=-Wl,-dead_strip ;;
Darwin:x86_64) platform=$ROOT/MacOSX/amd64; deadstrip=-Wl,-dead_strip ;;
Linux:aarch64) platform=$ROOT/Linux/arm64; deadstrip=-Wl,--gc-sections ;;
Linux:x86_64) platform=$ROOT/Linux/amd64; deadstrip=-Wl,--gc-sections ;;
*) echo "SKIP: unsupported host for draw name test"; exit 0 ;;
esac

if [ ! -f "$platform/include/lib9.h" ] || [ ! -f "$platform/lib/lib9.a" ]; then
	echo "FAIL: build the host libraries before draw_name_test.sh" >&2
	exit 1
fi

${CC:-cc} -DEMU -ffunction-sections -fdata-sections "$deadstrip" \
	-Wno-everything -I"$ROOT/emu/port" -I"$platform/include" \
	-I"$ROOT/include" -I"$ROOT/libinterp" \
	"$ROOT/tests/host/draw_name_helper.c" \
	"$platform/lib/libmemlayer.a" "$platform/lib/libmemdraw.a" \
	"$platform/lib/libdraw.a" "$platform/lib/lib9.a" -lm -lpthread \
	-o "$tmp"
"$tmp"
