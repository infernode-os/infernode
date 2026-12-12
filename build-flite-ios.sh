#!/bin/sh
# build-flite-ios.sh — cross-compile flite for iOS arm64.
#
# The iOS analogue of build-flite-android.sh: the speech engine (#W,
# emu/port/devspeech.c) speaks with flite's built-in voices where it is
# linked in.  Built here against the iOS SDK as static libraries, which
# emu/iOS's mkfile-speech and build-ios-app.sh link when they are
# present.  Without them the iPhone's #W says "tts none".
#
# Output: $SDK_HOME/flite-ios-<sim|dev>-arm64/{include/flite,lib}
# flite is BSD-style.  Idempotent; --force rebuilds.  macOS host only.
#
# NOT YET RUN: written on 2026-12-12 on a machine with no Xcode, from
# the Android script.  The first run on a Mac is its test.
set -eu

SDK_HOME=${SDK_HOME:-$HOME/sdks}
IOSSDK=${IOSSDK:-iphonesimulator}
IOSMIN=${IOSMIN:-14.0}
SRC=${FLITE_SRC:-$HOME/src/flite}
case "$IOSSDK" in
iphonesimulator) SLICE=sim; TRIPLE=arm64-apple-ios$IOSMIN-simulator ;;
iphoneos) SLICE=dev; TRIPLE=arm64-apple-ios$IOSMIN ;;
*) echo "ERROR: IOSSDK must be iphonesimulator or iphoneos (got $IOSSDK)" >&2; exit 1 ;;
esac
PREFIX=$SDK_HOME/flite-ios-$SLICE-arm64
FORCE=0
for arg in "$@"; do
	case "$arg" in
	--force) FORCE=1 ;;
	esac
done
if [ "$(uname -s)" != Darwin ]; then
	echo "ERROR: iOS builds require a macOS host." >&2; exit 1
fi
if [ $FORCE = 0 ] && [ -f "$PREFIX/lib/libflite.a" ]; then
	echo "::: flite already installed at $PREFIX (use --force to rebuild)"
	exit 0
fi
SDKPATH=$(xcrun --sdk "$IOSSDK" --show-sdk-path)
[ -d "$SRC" ] || git clone --depth 1 https://github.com/festvox/flite "$SRC"
cd "$SRC"
git clean -fdxq
CC="$(xcrun --sdk "$IOSSDK" -f clang) -target $TRIPLE -isysroot $SDKPATH" \
AR=$(xcrun --sdk "$IOSSDK" -f ar) RANLIB=$(xcrun --sdk "$IOSSDK" -f ranlib) CFLAGS="-O2" \
	./configure --host=aarch64-apple-darwin --with-audio=none --disable-shared >/dev/null
# the libraries are made before the tools, which fail: that is expected
make -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)" >/dev/null 2>&1 || true
# flite names its build directory after the target it was configured for
L=$(ls -d build/*/lib 2>/dev/null | head -1)
[ -n "$L" ] || { echo "ERROR: flite made no build/*/lib" >&2; exit 1; }
for a in flite flite_cmulex flite_usenglish flite_cmu_us_slt flite_cmu_us_rms flite_cmu_us_awb flite_cmu_us_kal16; do
	[ -f "$L/lib$a.a" ] || { echo "ERROR: lib$a.a was not built (in $L)" >&2; exit 1; }
done
mkdir -p "$PREFIX/lib" "$PREFIX/include/flite"
for a in flite flite_cmulex flite_usenglish flite_cmu_us_slt flite_cmu_us_rms flite_cmu_us_awb flite_cmu_us_kal16; do
	cp "$L/lib$a.a" "$PREFIX/lib/"
done
cp include/*.h "$PREFIX/include/flite/"
ls -l "$PREFIX/lib/"*.a
echo "::: flite ($(git rev-parse --short HEAD)) for iOS $SLICE arm64 at $PREFIX"
