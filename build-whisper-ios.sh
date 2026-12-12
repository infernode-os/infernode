#!/bin/sh
# build-whisper-ios.sh — cross-compile whisper.cpp for iOS arm64.
#
# The iOS analogue of build-whisper-android.sh: the emulator's speech
# engine (#W, emu/port/devspeech.c) recognises with whisper.cpp where
# it is linked in, and a phone has no local install, so it is built
# here against the iOS SDK as static libraries, which emu/iOS's
# mkfile-speech and build-ios-app.sh link when they are present.
# Without them the iPhone's #W says "stt none".
#
# Output: $SDK_HOME/whisper-ios-<sim|dev>-arm64/{include,lib}
#   lib/libwhisper.a libggml.a libggml-cpu.a libggml-base.a, include/whisper.h
#
# CPU only, as on Android: no Metal, no Core ML, no Accelerate, no
# OpenMP (the same four libraries and nothing else to link).  whisper.cpp
# is MIT.  Idempotent; --force rebuilds.  macOS host only.
#
# NOT YET RUN: written on 2026-12-12 on a machine with no Xcode, from
# the Android script and build-sdl3-ios.sh.  The first run on a Mac is
# its test.
set -eu

SDK_HOME=${SDK_HOME:-$HOME/sdks}
IOSSDK=${IOSSDK:-iphonesimulator}
IOSMIN=${IOSMIN:-14.0}
SRC=${WHISPER_SRC:-$HOME/src/whisper.cpp}
REF=${WHISPER_REF:-master}
case "$IOSSDK" in
iphonesimulator) SLICE=sim ;;
iphoneos) SLICE=dev ;;
*) echo "ERROR: IOSSDK must be iphonesimulator or iphoneos (got $IOSSDK)" >&2; exit 1 ;;
esac
PREFIX=$SDK_HOME/whisper-ios-$SLICE-arm64
FORCE=0
for arg in "$@"; do
	case "$arg" in
	--force) FORCE=1 ;;
	esac
done

if [ "$(uname -s)" != Darwin ]; then
	echo "ERROR: iOS builds require a macOS host." >&2; exit 1
fi
command -v cmake >/dev/null 2>&1 || { echo "ERROR: cmake not found (brew install cmake)." >&2; exit 1; }
xcrun --sdk "$IOSSDK" --show-sdk-path >/dev/null 2>&1 || { echo "ERROR: SDK '$IOSSDK' not available (install Xcode)." >&2; exit 1; }
if [ $FORCE = 0 ] && [ -f "$PREFIX/lib/libwhisper.a" ]; then
	echo "::: whisper.cpp already installed at $PREFIX (use --force to rebuild)"
	exit 0
fi
if [ ! -d "$SRC" ]; then
	git clone --depth 1 --branch "$REF" https://github.com/ggml-org/whisper.cpp "$SRC"
fi
B=$SRC/build-ios-$SLICE-arm64
rm -rf "$B"
cmake -S "$SRC" -B "$B" \
	-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$IOSSDK" \
	-DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOSMIN" \
	-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
	-DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
	-DWHISPER_COREML=OFF -DGGML_METAL=OFF -DGGML_ACCELERATE=OFF -DGGML_BLAS=OFF \
	-DGGML_OPENMP=OFF -DGGML_NATIVE=OFF \
	-DCMAKE_INSTALL_PREFIX="$PREFIX"
cmake --build "$B" -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
cmake --install "$B"
ls -l "$PREFIX/lib/"*.a
echo "::: whisper.cpp ($(git -C "$SRC" rev-parse --short HEAD)) for iOS $SLICE arm64 at $PREFIX"
