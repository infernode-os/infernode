#!/bin/sh
#
# ios_objc_arc_test.sh - the iOS emulator's Objective-C bridges
# (emu/iOS/*.m) are built with ARC, as they are written.
#
# They were built under manual reference counting: an NSString made in
# a block on the main queue (an error message) was autoreleased there
# and read freed by the kproc waiting for it.  A Face ID cancelled at
# the login screen (phonebridge_bio_retrieve's error path) faulted the
# emulator in objc_msgSend, and the login screen took no input again.
# The fault needs a phone; this holds the build to ARC:
#   - emu/iOS/mkfile-g's rule for .m files passes -fobjc-arc
#   - with Xcode, every emu/iOS/*.m compiles under ARC against the
#     iOS SDK (it does not under manual counting's rules alone: ARC
#     refuses what would not be counted right)
# No emulator needed.
#
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

rule=$(awk '/^%\.\$O: %\.m/{getline; print; exit}' "$ROOT/emu/iOS/mkfile-g")
case "$rule" in
*-fobjc-arc*) pass "emu/iOS/mkfile-g builds .m files with ARC ($rule)" ;;
*) bad "emu/iOS/mkfile-g's .m rule has no -fobjc-arc: '$rule'" ;;
esac

if ! command -v xcrun >/dev/null 2>&1 || ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
	echo "SKIP: no Xcode iOS SDK to compile the bridges with"
	exit $fail
fi
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
SDLINC=${SDL3_IOS_INCLUDE:-$HOME/sdks/SDL3-ios-dev-arm64/include}
for m in "$ROOT"/emu/iOS/*.m; do
	if grep -q 'SDL3/' "$m" && [ ! -d "$SDLINC/SDL3" ]; then
		echo "SKIP: $(basename "$m") needs SDL3 for iOS (SDL3_IOS_INCLUDE)"
		continue
	fi
	if out=$(cd "$ROOT/emu/iOS" && xcrun --sdk iphoneos clang -arch arm64 -isysroot "$SDK" \
		-miphoneos-version-min=14.0 -fobjc-arc -fsyntax-only -DEMU -I. -I../port \
		-I"$ROOT/iOS/arm64/include" -I"$ROOT/include" -I"$ROOT/libinterp" -I"$SDLINC" \
		"$(basename "$m")" 2>&1); then
		pass "$(basename "$m") compiles under ARC"
	else
		bad "$(basename "$m") under ARC: $(echo "$out" | grep error: | head -3)"
	fi
done
exit $fail
