#!/bin/sh
#
# build-ios-appstore.sh — the InferNode iOS app as an App Store archive,
# and, given an App Store Connect API key, signed and sent to TestFlight.
#
# Pipeline: device slices of the Inferno C libs and SDL3 -> libemu and the
# staged root (build-ios-app.sh --gui --stage) -> xcodegen (project.yml)
# -> xcodebuild archive -> xcodebuild -exportArchive (upload).
#
# Signing is Xcode's automatic (cloud-managed) signing under team
# TJ448C32Q3, authorised by an App Store Connect API key with the Admin
# role, so no certificate or profile is kept anywhere. Without the key the
# archive is built unsigned and checked, which is what a pull request runs.
#
# Environment:
#   ASC_KEY_ID, ASC_ISSUER_ID   the API key's id and issuer id
#   ASC_KEY_PATH                the key's .p8 file
#   MARKETING_VERSION           the version shown in the store (CI passes the InferNode release tag; default 0.1)
#   BUILD_NUMBER                CFBundleVersion, higher with each upload
#                               (default: the commit count)
#   UPLOAD=1                    send the signed build to App Store Connect;
#                               otherwise export an .ipa into build/ios/export
#
# Prereqs: macOS with Xcode 26 or later (App Store Connect refuses builds
# from older SDKs since 28 April 2026), cmake, xcodegen, and the host's mk
# and limbo and the Dis tree built (see the iOS job in ci.yml).

set -eu

ROOT="$(cd "$(dirname "$0")" && pwd)"
export ROOT
cd "$ROOT"

OUT="$ROOT/build/ios"
ARCHIVE="$OUT/InferNode.xcarchive"
# The app record's earlier uploads (Nov 2026) were version 0.1 with
# timestamp build numbers (YYYYMMDDHHMM); App Store Connect wants each new
# build of a version numbered above the last, so keep that scheme (UTC).
MARKETING_VERSION=${MARKETING_VERSION:-0.1}
BUILD_NUMBER=${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}
# Apple developer team that signs. Synectify Pte Ltd's team by default;
# NERV Systems LLC's once it has enrolled (set the repository variable
# IOS_APPLE_TEAM in CI, or APPLE_TEAM here, to its 10-character team ID).
TEAM=${APPLE_TEAM:-TJ448C32Q3}
case "$TEAM" in
	[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]) ;;
	*) echo "ERROR: APPLE_TEAM must be a 10-character team ID, got '$TEAM'" >&2; exit 1 ;;
esac

if [ "$(uname -s)" != "Darwin" ]; then
	echo "ERROR: iOS builds require a macOS host." >&2; exit 1
fi
SDKVER=$(xcrun --sdk iphoneos --show-sdk-version)
echo "=== InferNode App Store build $MARKETING_VERSION ($BUILD_NUMBER), $(xcodebuild -version | head -1), iOS SDK $SDKVER ==="
case "$SDKVER" in
	1[0-9].*|2[0-5].*)
		echo "ERROR: iOS SDK $SDKVER: App Store Connect takes only builds made with Xcode 26 / the iOS 26 SDK or later." >&2
		exit 1 ;;
esac
command -v xcodegen >/dev/null || { echo "ERROR: xcodegen not found (brew install xcodegen)." >&2; exit 1; }

# --- device slices, libemu, staged root ---------------------------------
IOSSDK=iphoneos ./build-ios-arm64.sh
IOSSDK=iphoneos ./build-sdl3-ios.sh
IOSSDK=iphoneos ./build-ios-app.sh --gui --stage

# --- Xcode project ------------------------------------------------------
xcodegen generate --spec project.yml

SIGNED=0
AUTH=""
if [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -f "${ASC_KEY_PATH:-/nonexistent}" ]; then
	SIGNED=1
	AUTH="-allowProvisioningUpdates -authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
fi

rm -rf "$ARCHIVE" "$OUT/export"
mkdir -p "$OUT"
echo "=== archiving ($( [ $SIGNED -eq 1 ] && echo "signed, team $TEAM" || echo "unsigned: no App Store Connect key") ) ==="
if [ "$SIGNED" -eq 1 ]; then
	# shellcheck disable=SC2086
	xcodebuild -project InferNode.xcodeproj -scheme InferNode \
		-configuration Release -destination generic/platform=iOS \
		-archivePath "$ARCHIVE" $AUTH \
		MARKETING_VERSION="$MARKETING_VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
		DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic \
		archive
else
	xcodebuild -project InferNode.xcodeproj -scheme InferNode \
		-configuration Release -destination generic/platform=iOS \
		-archivePath "$ARCHIVE" \
		MARKETING_VERSION="$MARKETING_VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
		CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
		archive
fi

# --- check what App Store validation checks first -----------------------
APP="$ARCHIVE/Products/Applications/InferNode.app"
test -x "$APP/InferNode" || { echo "ERROR: no executable in $APP" >&2; exit 1; }
PL="$APP/Info.plist"
fail=0
for k in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion CFBundleIconName \
	DTPlatformName DTSDKName MinimumOSVersion UILaunchScreen \
	NSCameraUsageDescription NSMicrophoneUsageDescription NSLocationWhenInUseUsageDescription \
	NSContactsUsageDescription NSMotionUsageDescription NSFaceIDUsageDescription NSLocalNetworkUsageDescription \
	NSBluetoothAlwaysUsageDescription; do
	v=$(/usr/libexec/PlistBuddy -c "Print :$k" "$PL" 2>/dev/null) || { echo "MISSING Info.plist key: $k"; fail=1; continue; }
	printf '  %-38s %s\n' "$k" "$(echo "$v" | head -1 | cut -c1-70)"
done
[ "$(/usr/libexec/PlistBuddy -c 'Print :DTPlatformName' "$PL")" = iphoneos ] || { echo "ERROR: DTPlatformName is not iphoneos"; fail=1; }
test -f "$APP/PrivacyInfo.xcprivacy" || { echo "MISSING PrivacyInfo.xcprivacy"; fail=1; }
test -f "$APP/root-exec" || { echo "MISSING root-exec"; fail=1; }
MINOS=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$PL" 2>/dev/null || echo 0)
[ "${MINOS%%.*}" -ge 15 ] || { echo "ERROR: MinimumOSVersion $MINOS is below 15.0 (App Store Connect refuses it from April 2027)"; fail=1; }
test -f "$APP/Assets.car" || { echo "MISSING Assets.car (app icon)"; fail=1; }
/usr/libexec/PlistBuddy -c "Print :CFBundleIcons" "$APP/Info.plist" >/dev/null 2>&1 || { echo "MISSING CFBundleIcons (asset catalog not compiled into Info.plist)"; fail=1; }
for d in dis lib fonts n mnt tmp usr; do
	test -d "$APP/root/$d" || { echo "MISSING root/$d"; fail=1; }
done
test -f "$APP/root/dis/emuinit.dis" || { echo "MISSING root/dis/emuinit.dis"; fail=1; }
lipo -archs "$APP/InferNode" | grep -qw arm64 || { echo "ERROR: executable is not arm64"; fail=1; }
# no simulator slice may be linked into a store build
if otool -l "$APP/InferNode" | grep -A4 LC_BUILD_VERSION | grep -qE 'platform (7|IOSSIMULATOR)$'; then
	echo "ERROR: simulator platform in executable"; fail=1
fi
echo "  bundle size: $(du -sh "$APP" | cut -f1)"
[ "$fail" -eq 0 ] || { echo "ERROR: the archive would fail App Store validation" >&2; exit 1; }
echo "archive checks OK: $ARCHIVE"

if [ "$SIGNED" -ne 1 ]; then
	# asked to upload with no key: not a success with nothing uploaded
	if [ "${UPLOAD:-0}" = 1 ]; then
		echo "ERROR: UPLOAD=1 and no App Store Connect key: nothing can be uploaded" >&2
		exit 1
	fi
	echo "Unsigned archive only (no App Store Connect key)."
	exit 0
fi

# --- export: an .ipa, or straight to App Store Connect ------------------
DEST=export
[ "${UPLOAD:-0}" = 1 ] && DEST=upload
sed "s/@DESTINATION@/$DEST/; s/@TEAM@/$TEAM/" emu/iOS/app/ExportOptions.plist.in >"$OUT/ExportOptions.plist"
echo "=== exportArchive (destination: $DEST) ==="
# shellcheck disable=SC2086
xcodebuild -exportArchive -archivePath "$ARCHIVE" \
	-exportOptionsPlist "$OUT/ExportOptions.plist" -exportPath "$OUT/export" $AUTH
if [ "$DEST" = upload ]; then
	echo "Uploaded InferNode $MARKETING_VERSION ($BUILD_NUMBER) to App Store Connect; TestFlight lists it once Apple has processed it."
else
	ls -l "$OUT/export"
fi
