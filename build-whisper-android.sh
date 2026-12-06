#!/bin/sh
# build-whisper-android.sh — cross-compile whisper.cpp for Android arm64.
#
# The emulator's speech engine (#W, emu/port/devspeech.c) recognises
# with whisper.cpp where it is linked in.  A desktop gets it from a
# local install (pkg-config); a phone has no such thing, so it is built
# here against the NDK as static libraries, which emu/Android's
# mkfile-speech links into libemu.so when they are present.  Without
# them the phone's #W says "stt none" and the phone must borrow an
# engine from another machine.
#
# Output: $SDK_HOME/whisper-android-arm64/{include,lib}
#   lib/libwhisper.a libggml.a libggml-cpu.a libggml-base.a, include/whisper.h
#
# The source is WHISPER_SRC (default $HOME/src/whisper.cpp, cloned at
# WHISPER_REF if it is not there).  Idempotent; --force rebuilds.
# whisper.cpp is MIT.  No OpenMP (one thing less to link), CPU only.
set -eu

SDK_HOME=${SDK_HOME:-$HOME/sdks}
NDK=${ANDROID_NDK_HOME:-$HOME/Android/Sdk/ndk/android-ndk-r29}
SRC=${WHISPER_SRC:-$HOME/src/whisper.cpp}
REF=${WHISPER_REF:-master}
ABI=arm64-v8a
PREFIX=$SDK_HOME/whisper-android-arm64
FORCE=0
for arg in "$@"; do
	case "$arg" in
	--force) FORCE=1 ;;
	esac
done

if [ $FORCE = 0 ] && [ -f "$PREFIX/lib/libwhisper.a" ]; then
	echo "::: whisper.cpp already installed at $PREFIX (use --force to rebuild)"
	exit 0
fi
if [ ! -d "$NDK" ]; then
	echo "ERROR: Android NDK not found at $NDK (set ANDROID_NDK_HOME)" >&2
	exit 1
fi
if [ ! -d "$SRC" ]; then
	git clone --depth 1 --branch "$REF" https://github.com/ggml-org/whisper.cpp "$SRC"
fi
B=$SRC/build-android-arm64
rm -rf "$B"
cmake -S "$SRC" -B "$B" \
	-DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
	-DANDROID_ABI=$ABI -DANDROID_PLATFORM=android-28 \
	-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
	-DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
	-DGGML_OPENMP=OFF -DGGML_NATIVE=OFF \
	-DCMAKE_INSTALL_PREFIX="$PREFIX"
cmake --build "$B" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
cmake --install "$B"
ls -l "$PREFIX/lib/"*.a
echo "::: whisper.cpp ($(git -C "$SRC" rev-parse --short HEAD)) for Android arm64 at $PREFIX"
