#!/bin/sh
#
# tests/host/libdraw_noglyph_test.sh
#
# Text in a font with no glyph for a character, and nothing at rune 0 to
# show in its place (#1488).  cachechars (libdraw/font.c) stepped over
# such a character without counting it, so measuring or drawing runes,
# which need not end in 0 (Tk's hidden entry passes one), went on past
# their end: on a board's login screen, over the kernel's stack.  Here
# the runes end at a page that cannot be read, and the widths are those
# of the characters the length covers and no others.
#
# Needs the host libraries built; no emulator.
#
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
case $(uname -s) in
Darwin)	syshost=MacOSX; gc=-Wl,-dead_strip ;;
Linux)	syshost=Linux; gc=-Wl,--gc-sections ;;
*)	echo "SKIP: unsupported host"; exit 77 ;;
esac
case $(uname -m) in
arm64|aarch64)	objtype=arm64 ;;
x86_64|amd64)	objtype=amd64 ;;
*)	echo "SKIP: unsupported architecture"; exit 77 ;;
esac
P=$ROOT/$syshost/$objtype
[ -f "$P/lib/lib9.a" ] ||
	{ echo "SKIP: build the host libraries first"; exit 77; }

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
${CC:-cc} -g -O1 -ffunction-sections -fdata-sections $gc \
	-I"$P/include" -I"$ROOT/include" \
	"$ROOT/tests/host/libdraw_noglyph_helper.c" \
	"$ROOT/libdraw/font.c" "$ROOT/libdraw/string.c" "$ROOT/libdraw/stringwidth.c" "$ROOT/libdraw/arith.c" \
	"$P/lib/lib9.a" -lm -o "$W/t" ||
	{ echo "FAIL: cannot build the test"; exit 1; }
"$W/t"
st=$?
[ $st -lt 128 ] || echo "FAIL: read past the end of the runes (signal $((st-128)))"
exit $st
