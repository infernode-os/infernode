#!/bin/sh
# build-flite-android.sh — cross-compile flite for Android arm64.
#
# The emulator's speech engine (#W, emu/port/devspeech.c) speaks with
# flite where it is linked in.  A desktop has flite1-dev; a phone has
# nothing, so its static libraries are built here against the NDK, and
# emu/Android's mkfile-speech links them into libemu.so when present.
# Without them the phone's #W says "tts none".
#
# Output: $SDK_HOME/flite-android-arm64/{include/flite,lib}
#   the voices devspeech.c knows (slt, rms, awb, kal16), usenglish,
#   cmulex and flite itself.  flite's licence is BSD-style.
#
# Only the libraries are built: flite's own tools do not compile for
# Android and are not wanted.  Idempotent; --force rebuilds.
set -eu

SDK_HOME=${SDK_HOME:-$HOME/sdks}
NDK=${ANDROID_NDK_HOME:-$HOME/Android/Sdk/ndk/android-ndk-r29}
SRC=${FLITE_SRC:-$HOME/src/flite}
PREFIX=$SDK_HOME/flite-android-arm64
case "$(uname -s)" in
Darwin*) TAG=darwin-x86_64 ;;
*) TAG=linux-x86_64 ;;
esac
T=$NDK/toolchains/llvm/prebuilt/$TAG/bin
FORCE=0
for arg in "$@"; do
	case "$arg" in
	--force) FORCE=1 ;;
	esac
done
if [ $FORCE = 0 ] && [ -f "$PREFIX/lib/libflite.a" ]; then
	echo "::: flite already installed at $PREFIX (use --force to rebuild)"
	exit 0
fi
[ -d "$NDK" ] || { echo "ERROR: Android NDK not found at $NDK (set ANDROID_NDK_HOME)" >&2; exit 1; }
[ -d "$SRC" ] || git clone --depth 1 https://github.com/festvox/flite "$SRC"
cd "$SRC"
git clean -fdxq
# -fPIC: the libraries go into libemu.so
CC=$T/aarch64-linux-android28-clang AR=$T/llvm-ar RANLIB=$T/llvm-ranlib CFLAGS="-O2 -fPIC" \
	./configure --host=aarch64-linux-android --with-audio=none --disable-shared >/dev/null
# the libraries are made before the tools, which fail: that is expected
make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" >/dev/null 2>&1 || true
L=build/aarch64-linux-android/lib
for a in flite flite_cmulex flite_usenglish flite_cmu_us_slt flite_cmu_us_rms flite_cmu_us_awb flite_cmu_us_kal16; do
	[ -f "$L/lib$a.a" ] || { echo "ERROR: lib$a.a was not built" >&2; exit 1; }
done
mkdir -p "$PREFIX/lib" "$PREFIX/include/flite"
for a in flite flite_cmulex flite_usenglish flite_cmu_us_slt flite_cmu_us_rms flite_cmu_us_awb flite_cmu_us_kal16; do
	cp "$L/lib$a.a" "$PREFIX/lib/"
done
cp include/*.h "$PREFIX/include/flite/"
ls -l "$PREFIX/lib/"*.a
echo "::: flite ($(git rev-parse --short HEAD)) for Android arm64 at $PREFIX"
