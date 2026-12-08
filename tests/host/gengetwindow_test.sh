#!/bin/sh
#
# tests/host/gengetwindow_test.sh
#
# `gengetwindow` (libdraw/init.c) compiled on the host with stubs
# (tests/host/gengetwindow_helper.c) and run: when the window's name
# changes between its read and the attach, the name is read again, the
# attach retried once, the old window, screen and image freed once each
# and the discarded image not reused; when `winname` cannot be read, its
# descriptor is closed and the display's image used. The resize race
# reused a discarded window image (9front 7658855d). No emulator needed.
#

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
tmp=${TMPDIR:-/tmp}/infernode-gengetwindow.$$
trap 'rm -f "$tmp"' EXIT HUP INT TERM

case $(uname -s):$(uname -m) in
Darwin:arm64) platform=$ROOT/MacOSX/arm64; deadstrip=-Wl,-dead_strip ;;
Darwin:x86_64) platform=$ROOT/MacOSX/amd64; deadstrip=-Wl,-dead_strip ;;
Linux:aarch64) platform=$ROOT/Linux/arm64; deadstrip=-Wl,--gc-sections ;;
Linux:x86_64) platform=$ROOT/Linux/amd64; deadstrip=-Wl,--gc-sections ;;
*) echo "SKIP: unsupported host for gengetwindow test"; exit 0 ;;
esac

if [ ! -f "$platform/include/lib9.h" ] || [ ! -f "$platform/lib/lib9.a" ]; then
	echo "FAIL: build the host libraries before gengetwindow_test.sh" >&2
	exit 1
fi

${CC:-cc} -ffunction-sections -fdata-sections "$deadstrip" \
	-I"$platform/include" -I"$ROOT/include" \
	"$ROOT/tests/host/gengetwindow_helper.c" \
	"$ROOT/libdraw/init.c" \
	"$platform/lib/lib9.a" \
	-o "$tmp"
"$tmp"
