#!/bin/sh
#
# build-ios-app.sh — assemble + install the InferNode iOS .app on the
# simulator (hellaphone Phase 2b).
#
# Two modes:
#   headless (default, B0) — libemu links stubs-headless; the app boots
#     emu -c0 and runs the Limbo test runner. With --verify it launches,
#     captures the console, and asserts the tests passed.
#   --gui (B1.2) — libemu links the SDL3 backend; the app is bootstrapped
#     by SDL3 (UIKit + Metal) and boots the lucifer GUI. Launches and
#     screenshots (no PASS assertion — it's a GUI).
#
# Pipeline: archive libemu.a (mk libemu, -DEMU_NO_MAIN) -> compile the
# UIKit entry point -> link against libemu + the Inferno C libs (+ SDL3
# for --gui) -> assemble <App>.app with a bundled Inferno root under
# <App>.app/root -> ad-hoc codesign -> install on the booted simulator.
#
# Simulator only for now — device builds need an Apple Development cert +
# provisioning profile (see emu/iOS/README.md, Phase B3).
#
# Prereqs: a Mac with Xcode; the Inferno C libs cross-built
# (./build-ios-arm64.sh -> iOS/arm64/lib/*.a); and for --gui, SDL3
# cross-built (./build-sdl3-ios.sh -> ~/sdks/SDL3-ios-sim-arm64).
#
# Usage:
#   ./build-ios-arm64.sh          # once, to build the C libs
#   ./build-ios-app.sh --verify   # headless: build, install, assert PASS
#   ./build-sdl3-ios.sh           # once, for the GUI
#   ./build-ios-app.sh --gui      # GUI: build, install, launch, screenshot
#
# App Store (build-ios-appstore.sh): --stage builds libemu and stages the
# bundle's root, root-exec and Info.plist under iOS/arm64/appbundle/ for
# the xcodegen target in project.yml, then stops: Xcode compiles, links,
# signs and archives. Nothing is installed.
#   IOSSDK=iphoneos ./build-ios-app.sh --gui --stage
#

set -eu

ROOT="$(cd "$(dirname "$0")" && pwd)"
export ROOT
# The host tools (mk, limbo) are built for the Mac this runs on: an
# Apple silicon or an Intel Mac both cross-build the arm64 iOS app.
# macOS's bash 3.2 can't parse a case pattern's ")" inside $(...), so use if.
if [ -z "${HOSTOBJ:-}" ]; then
	if [ "$(uname -m)" = x86_64 ]; then HOSTOBJ=amd64; else HOSTOBJ=arm64; fi
fi
HOSTBIN="$ROOT/MacOSX/$HOSTOBJ/bin"
export PATH="$HOSTBIN:$PATH"

IOSSDK=${IOSSDK:-iphonesimulator}
IOSMIN=${IOSMIN:-15.0}
# IOS_BUNDLE_ID: the app under another id (and IOS_APP_NAME, another
# name), beside the one a phone already has: a test build that does not
# take the place of its owner's InferNode.  On a device it is signed
# with a wildcard team profile where there is none for the id itself.
BUNDLE_ID=${IOS_BUNDLE_ID:-os.infernode.ios}
APPDIR="$ROOT/iOS/arm64/InferNode.app"

VERIFY=0
GUI=0
STAGE=0
for arg in "$@"; do
	case "$arg" in
		--verify) VERIFY=1 ;;
		--gui) GUI=1 ;;
		--stage) STAGE=1 ;;	# libemu + staged root for project.yml, then stop
		--device) IOSSDK=iphoneos ;;	# real hardware (signed); else simulator
		*) echo "unknown arg: $arg" >&2; exit 1 ;;
	esac
done

# Device vs simulator: pick the matching SDL3 slice (sim/dev) and ABI.
if [ "$IOSSDK" = "iphoneos" ]; then
	IS_DEVICE=1; SDL3_SLICE=dev
else
	IS_DEVICE=0; SDL3_SLICE=sim
fi

# Mode-specific knobs: which entry point, libemu backend, link flags,
# and which Inferno dirs to bundle as the root.
SDL3_PREFIX=${SDL3_PREFIX:-$HOME/sdks/SDL3-ios-$SDL3_SLICE-arm64}
if [ "$GUI" -eq 1 ]; then
	MODE="GUI (SDL3/Metal — lucifer)"
	APPSRC=main_ios_gui.m
	MK_GUI="GUIBACK=sdl3 SDL3_PREFIX=$SDL3_PREFIX"
	CC_EXTRA_INC="-I$SDL3_PREFIX/include"
	GUI_LINK="-L$SDL3_PREFIX/lib -lSDL3 \
		-framework Metal -framework QuartzCore -framework CoreGraphics \
		-framework CoreMedia -framework CoreVideo -framework CoreAudio \
		-framework AudioToolbox -framework AVFoundation -framework CoreBluetooth \
		-framework CoreMotion -framework GameController -framework OpenGLES \
		-weak_framework CoreHaptics"
	STAGE_DIRS="dis lib fonts icons man"	# icons: icon(2)'s glyphs (/icons/ui), Tk's cursors (/icons/tk); man: wm/man
else
	MODE="headless"
	APPSRC=main_ios.m
	MK_GUI=""
	CC_EXTRA_INC=""
	GUI_LINK=""
	STAGE_DIRS="dis tests lib"
fi

# The speech engine's two halves (#W, emu/iOS/mkfile-speech): linked
# where build-whisper-ios.sh and build-flite-ios.sh have put them, by
# the same test the mkfile makes for the compile flags.
WHISPER_PREFIX=${WHISPER_PREFIX:-$HOME/sdks/whisper-ios-$SDL3_SLICE-arm64}
FLITE_PREFIX=${FLITE_PREFIX:-$HOME/sdks/flite-ios-$SDL3_SLICE-arm64}
SPEECH_LINK=""
SPEECH_SAYS="stt none, tts none"
if [ -f "$WHISPER_PREFIX/lib/libwhisper.a" ]; then
	SPEECH_LINK="$SPEECH_LINK -L$WHISPER_PREFIX/lib -lwhisper -lggml -lggml-cpu -lggml-base -lc++"
	SPEECH_SAYS="stt whisper"
else
	SPEECH_SAYS="stt none"
fi
if [ -f "$FLITE_PREFIX/lib/libflite.a" ]; then
	SPEECH_LINK="$SPEECH_LINK -L$FLITE_PREFIX/lib -lflite_cmu_us_slt -lflite_cmu_us_rms -lflite_cmu_us_awb -lflite_cmu_us_kal16 -lflite_usenglish -lflite_cmulex -lflite"
	SPEECH_SAYS="$SPEECH_SAYS, tts flite"
else
	SPEECH_SAYS="$SPEECH_SAYS, tts none"
fi

ONNX_PREFIX=${ONNX_PREFIX:-$HOME/sdks/onnxruntime-ios-$SDL3_SLICE-arm64}
if [ -f "$ONNX_PREFIX/include/onnxruntime_c_api.h" ] && [ -d "$ONNX_PREFIX/onnxruntime.framework" ] && [ -f "$FLITE_PREFIX/lib/libflite.a" ]; then
	SPEECH_SAYS="$SPEECH_SAYS, onnx (Parakeet, Kokoro)"
	ONNX_FRAMEWORK="$ONNX_PREFIX/onnxruntime.framework"
else
	ONNX_FRAMEWORK=""
fi

echo "=== InferNode iOS app build (Phase 2b) — $MODE; speech: $SPEECH_SAYS ==="

# --- host / SDK checks --------------------------------------------------
if [ "$(uname -s)" != "Darwin" ]; then
	echo "ERROR: iOS builds require a macOS host." >&2; exit 1
fi
case "$IOSSDK" in
	iphonesimulator) IOSTRIPLE=arm64-apple-ios${IOSMIN}-simulator ;;
	iphoneos)        IOSTRIPLE=arm64-apple-ios${IOSMIN} ;;
	*) echo "ERROR: IOSSDK must be iphonesimulator or iphoneos (got $IOSSDK)" >&2; exit 1 ;;
esac
SDKPATH=$(xcrun --sdk "$IOSSDK" --show-sdk-path)
CLANG=$(xcrun --sdk "$IOSSDK" -f clang)

if [ ! -f "$ROOT/iOS/arm64/lib/lib9.a" ]; then
	echo "ERROR: Inferno C libs missing. Run ./build-ios-arm64.sh first." >&2
	exit 1
fi
if [ "$GUI" -eq 1 ] && [ ! -f "$SDL3_PREFIX/lib/libSDL3.a" ]; then
	echo "ERROR: SDL3 not found at $SDL3_PREFIX. Run ./build-sdl3-ios.sh first." >&2
	exit 1
fi

# --- 1. libemu.a --------------------------------------------------------
echo "=== archiving libemu.a (emu objects, -DEMU_NO_MAIN${MK_GUI:+, sdl3}) ==="
cd "$ROOT/emu/iOS"
find . -maxdepth 1 \( -name '*.o' -o -name 'o.emu' -o -name 'emu.root.*' -o -name 'emu.c' \) -delete 2>/dev/null || true
# shellcheck disable=SC2086
mk -f mkfile-g IOSSDK="$IOSSDK" IOSTRIPLE="$IOSTRIPLE" IOSMIN="$IOSMIN" \
	$MK_GUI SPEECH_SLICE="$SDL3_SLICE" WHISPER_PREFIX="$WHISPER_PREFIX" FLITE_PREFIX="$FLITE_PREFIX" ONNX_PREFIX="$ONNX_PREFIX" \
	EMUOPTIONS=-DEMU_NO_MAIN libemu >/dev/null || {
		echo "ERROR: libemu.a build failed" >&2; exit 1; }

# --- stage for Xcode (--stage) -----------------------------------------
# What the xcodegen target in project.yml bundles: the Inferno root, the
# list of files that need their execute bits back, and Info.plist (this
# directory's, less the keys that name the simulator; Xcode writes the
# platform, SDK and DT* keys itself and takes the version and build
# number from MARKETING_VERSION and CURRENT_PROJECT_VERSION).
STAGEDIR="$ROOT/iOS/arm64/appbundle"
stage_root() {	# $1 = the directory to hold root/ and root-exec
	mkdir -p "$1/root"
	for d in $STAGE_DIRS; do
		[ -d "$ROOT/$d" ] && cp -R "$ROOT/$d" "$1/root/$d"
	done
	# No model and no voice is shipped: what the builder fetched for itself
	# (tools/speech-models.sh, speechmodel(1)) stays here.  The iPhone's user
	# fetches theirs from Settings > Speech, as on Android.
	rm -f "$1"/root/lib/speech/models/*.bin "$1"/root/lib/speech/models/.*.part 2>/dev/null || true
	rm -f "$1"/root/lib/speech/models/*.onnx "$1"/root/lib/speech/models/*.decoder \
		"$1"/root/lib/speech/models/*.joiner "$1"/root/lib/speech/models/*.tokens 2>/dev/null || true
	rm -rf "$1"/root/lib/speech/voices
	# Mountpoint dirs the boot mounts/binds onto (/n via mntgen, /tmp, /usr,
	# /mnt). macOS gets these from the full repo it boots from; the bundle
	# must supply them or `mount {mntgen} /n` (and the /usr,/tmp binds) fail
	# and the GUI never comes up. Empty is fine — they're mounted/written over.
	for d in n tmp usr mnt; do
		mkdir -p "$1/root/$d"
	done
	# and the mount points beneath them (mnt/xenith, mnt/acme, n/client, ...):
	# without /mnt/xenith, Xenith cannot mount its file system.
	(cd "$ROOT" && find mnt n -type d) | while read -r d; do
		mkdir -p "$1/root/$d"
	done
	# Installing the app clears the execute bits on every bundle file but the
	# binary, and scripts the boot runs directly (lib/sh/plumbrules) then fail
	# "not executable". List them; the app restores the bits on its copy.
	(cd "$1/root" && find . -type f -perm -u+x | sed 's|^\./||') >"$1/root-exec"
}
if [ "$STAGE" -eq 1 ]; then
	echo "=== staging $STAGEDIR (root: $STAGE_DIRS) ==="
	rm -rf "$STAGEDIR"
	stage_root "$STAGEDIR"
	cp "$ROOT/emu/iOS/app/Info.plist" "$STAGEDIR/Info.plist"
	# UIDeviceFamily comes from TARGETED_DEVICE_FAMILY in project.yml.
	for k in CFBundleSupportedPlatforms DTPlatformName MinimumOSVersion UIDeviceFamily; do
		/usr/libexec/PlistBuddy -c "Delete :$k" "$STAGEDIR/Info.plist" >/dev/null 2>&1 || true
	done
	/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable $(EXECUTABLE_NAME)' \
		-c 'Set :CFBundleShortVersionString $(MARKETING_VERSION)' \
		-c 'Set :CFBundleVersion $(CURRENT_PROJECT_VERSION)' "$STAGEDIR/Info.plist"
	# With our own Info.plist, Xcode does not add the asset catalog's icon
	# name, and App Store validation rejects a bundle without it.
	/usr/libexec/PlistBuddy -c 'Delete :CFBundleIconName' "$STAGEDIR/Info.plist" >/dev/null 2>&1 || true
	/usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string AppIcon' "$STAGEDIR/Info.plist"
	plutil -lint "$STAGEDIR/Info.plist"
	echo "staged: $STAGEDIR ($(du -sh "$STAGEDIR" | cut -f1)); now xcodegen generate + xcodebuild archive"
	exit 0
fi

# --- 2. compile the app entry point ------------------------------------
echo "=== compiling $APPSRC ==="
cd "$ROOT/emu/iOS/app"
APPOBJ=${APPSRC%.m}.o
# shellcheck disable=SC2086
"$CLANG" -c -target "$IOSTRIPLE" -isysroot "$SDKPATH" \
	-fobjc-arc -fmodules -O -g $CC_EXTRA_INC \
	-o "$APPOBJ" "$APPSRC" || {
		echo "ERROR: $APPSRC compile failed" >&2; exit 1; }

# --- 3. link the app executable ----------------------------------------
echo "=== linking executable ==="
LIBDIR="$ROOT/iOS/arm64/lib"
INFERNO_LIBS="$LIBDIR/libemu.a \
	$LIBDIR/libinterp.a $LIBDIR/libtk.a $LIBDIR/libmath.a $LIBDIR/libdraw.a \
	$LIBDIR/libmemlayer.a $LIBDIR/libmemdraw.a $LIBDIR/libkeyring.a \
	$LIBDIR/libsec.a $LIBDIR/libmp.a $LIBDIR/lib9.a"
rm -rf "$APPDIR"
mkdir -p "$APPDIR"
# shellcheck disable=SC2086
"$CLANG" -target "$IOSTRIPLE" -isysroot "$SDKPATH" \
	-o "$APPDIR/InferNode" \
	"$APPOBJ" $INFERNO_LIBS \
	-framework UIKit -framework Foundation -framework CoreFoundation \
	-framework MessageUI -framework CallKit -framework Contacts -framework CoreLocation -framework CoreMotion \
	-framework AVFoundation -framework CoreMedia -framework CoreVideo \
	-framework LocalAuthentication -framework Security \
	$GUI_LINK $SPEECH_LINK -lpthread -lm || {
		echo "ERROR: app link failed" >&2; exit 1; }

# --- 4. assemble the bundle --------------------------------------------
echo "=== assembling $APPDIR (root: $STAGE_DIRS) ==="
cp "$ROOT/emu/iOS/app/Info.plist" "$APPDIR/Info.plist"
cp "$ROOT/emu/iOS/app/PrivacyInfo.xcprivacy" "$APPDIR/PrivacyInfo.xcprivacy"
if [ "$BUNDLE_ID" != os.infernode.ios ]; then
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APPDIR/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName ${IOS_APP_NAME:-InferNode test}" "$APPDIR/Info.plist"
fi

# App icon (INFR-149): compile the asset catalog into the bundle and
# merge actool's CFBundleIcons keys into Info.plist. Best-effort — a
# failure here must not break the build (the app just ships iconless).
ICON_CATALOG="$ROOT/emu/iOS/app/Assets.xcassets"
if [ -d "$ICON_CATALOG" ]; then
	ICON_PARTIAL=$(mktemp -t infernode-appicon-XXXXXX.plist)
	if xcrun actool "$ICON_CATALOG" \
			--compile "$APPDIR" \
			--app-icon AppIcon \
			--platform "$IOSSDK" \
			--minimum-deployment-target "$IOSMIN" \
			--target-device iphone --target-device ipad \
			--output-partial-info-plist "$ICON_PARTIAL" \
			--output-format human-readable-text >/dev/null 2>&1; then
		/usr/libexec/PlistBuddy -c "Merge $ICON_PARTIAL" "$APPDIR/Info.plist" >/dev/null 2>&1 \
			&& echo "app icon: compiled AppIcon into bundle" \
			|| echo "WARNING: app-icon plist merge failed (app will be iconless)" >&2
	else
		echo "WARNING: actool failed — app ships without a custom icon" >&2
	fi
	rm -f "$ICON_PARTIAL"
fi
# Stage the Inferno root the app boots from (<App>.app/root). dis/ is the
# runtime (emuinit, sh, modules); tests/ has the compiled *_test.dis;
# lib/ carries the shell profile + lucifer boot; fonts/ feeds the GUI.
stage_root "$APPDIR"
# ONNX Runtime, for the speech engine's onnx voices and recogniser: the
# framework inside the app, which the engine opens at first use.
if [ -n "$ONNX_FRAMEWORK" ]; then
	mkdir -p "$APPDIR/Frameworks"
	cp -R "$ONNX_FRAMEWORK" "$APPDIR/Frameworks/"
fi
# IOS_RIG_HOOK: a test rig's hook (a shell script started at boot, which
# mounts the rig at IOS_RIG_ADDR and does what it says), for a phone
# under test and no other: whatever answers that address is obeyed.
if [ -n "${IOS_RIG_HOOK:-}" ] && [ -f "$IOS_RIG_HOOK" ] && [ -n "${IOS_RIG_ADDR:-}" ]; then
	cp "$IOS_RIG_HOOK" "$APPDIR/root/righook.sh"
	echo "$IOS_RIG_ADDR" > "$APPDIR/root/rigaddr"
	sed -i '' -e '/righook/d' "$APPDIR/root/lib/lucifer/boot-mobile.sh"
	awk '/^run \/lib\/lucifer\/boot.sh/ { print "sh -n /righook.sh &" } { print }' \
		"$APPDIR/root/lib/lucifer/boot-mobile.sh" > "$APPDIR/root/lib/lucifer/boot-mobile.sh.new" &&
		mv "$APPDIR/root/lib/lucifer/boot-mobile.sh.new" "$APPDIR/root/lib/lucifer/boot-mobile.sh"
	echo "    a rig's hook is in this app ($IOS_RIG_ADDR): a test build"
fi

# --- 5. codesign -------------------------------------------------------
# Simulator: ad-hoc (no identity). Device: real Apple Development cert +
# embedded provisioning profile + its entitlements. The profile and the
# matching identity are auto-detected from the bundle id unless overridden
# via IOS_PROFILE / IOS_IDENTITY.
if [ "$IS_DEVICE" -eq 1 ]; then
	echo "=== device code-sign ==="
	PROFILE="${IOS_PROFILE:-}"
	if [ -z "$PROFILE" ]; then
		for d in "$HOME/Library/MobileDevice/Provisioning Profiles" \
		         "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
			[ -d "$d" ] || continue
			for p in "$d"/*.mobileprovision; do
				[ -f "$p" ] || continue
				security cms -D -i "$p" >/tmp/_ppscan.plist 2>/dev/null || continue
				aid=$(/usr/libexec/PlistBuddy -c 'Print:Entitlements:application-identifier' /tmp/_ppscan.plist 2>/dev/null)
				# one this machine can sign with: a distribution (App
				# Store) profile for the same id, its certificate not
				# here, was taken when it came first ("no identity found")
				cert=$(python3 - /tmp/_ppscan.plist <<'PY'
import sys, plistlib, hashlib
p = plistlib.load(open(sys.argv[1], 'rb'))
print(hashlib.sha1(bytes(p['DeveloperCertificates'][0])).hexdigest().upper() if p.get('ProvisionedDevices') else '')
PY
)
				[ -n "$cert" ] && security find-identity -v -p codesigning | grep -q "$cert" || continue
				case "$aid" in
					*".$BUNDLE_ID") PROFILE="$p"; break ;;
				esac
			done
			[ -n "$PROFILE" ] && break
		done
	fi
	# none for this id: a wildcard profile of the team's (TEAM.*)
	if [ -z "$PROFILE" ]; then
		for d in "$HOME/Library/MobileDevice/Provisioning Profiles" \
		         "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
			[ -d "$d" ] || continue
			for p in "$d"/*.mobileprovision; do
				[ -f "$p" ] || continue
				security cms -D -i "$p" >/tmp/_ppscan.plist 2>/dev/null || continue
				aid=$(/usr/libexec/PlistBuddy -c 'Print:Entitlements:application-identifier' /tmp/_ppscan.plist 2>/dev/null)
				case "$aid" in
					*".*") PROFILE="$p"; break ;;
				esac
			done
			[ -n "$PROFILE" ] && break
		done
	fi
	if [ -z "$PROFILE" ] || [ ! -f "$PROFILE" ]; then
		echo "ERROR: no provisioning profile for '$BUNDLE_ID' found." >&2
		echo "  Create a development profile (in Xcode or the portal) that" >&2
		echo "  includes this device, or set IOS_PROFILE=/path/to.mobileprovision." >&2
		exit 1
	fi
	security cms -D -i "$PROFILE" >/tmp/_pp.plist 2>/dev/null
	cp "$PROFILE" "$APPDIR/embedded.mobileprovision"
	ENT=$(mktemp -t infernode-ent-XXXXXX.plist)
	/usr/libexec/PlistBuddy -x -c 'Print:Entitlements' /tmp/_pp.plist >"$ENT" 2>/dev/null
	# a wildcard profile's entitlements name TEAM.*: the app's are its own id's
	aid=$(/usr/libexec/PlistBuddy -c 'Print:application-identifier' "$ENT" 2>/dev/null)
	case "$aid" in
		*".*") /usr/libexec/PlistBuddy -c "Set :application-identifier ${aid%.\*}.$BUNDLE_ID" "$ENT" ;;
	esac
	# Signing identity = the cert the profile trusts (guaranteed to match).
	IDENTITY="${IOS_IDENTITY:-$(python3 - /tmp/_pp.plist <<'PY'
import sys, plistlib, hashlib
p = plistlib.load(open(sys.argv[1], 'rb'))
print(hashlib.sha1(bytes(p['DeveloperCertificates'][0])).hexdigest().upper())
PY
)}"
	echo "  profile : $(/usr/libexec/PlistBuddy -c 'Print:Name' /tmp/_pp.plist 2>/dev/null)"
	echo "  identity: $IDENTITY"
	# what is inside is signed first
	if [ -d "$APPDIR/Frameworks/onnxruntime.framework" ]; then
		codesign --force --sign "$IDENTITY" --timestamp=none "$APPDIR/Frameworks/onnxruntime.framework" || {
			echo "ERROR: codesign of onnxruntime.framework failed" >&2; rm -f "$ENT"; exit 1; }
	fi
	codesign --force --sign "$IDENTITY" --entitlements "$ENT" \
		--generate-entitlement-der --timestamp=none "$APPDIR" || {
			echo "ERROR: device codesign failed" >&2; rm -f "$ENT"; exit 1; }
	rm -f "$ENT"
else
	codesign --force --sign - --timestamp=none "$APPDIR" >/dev/null 2>&1 || {
		echo "WARNING: ad-hoc codesign failed (simulator may still run it)" >&2; }
fi

echo "built: $APPDIR ($(du -sh "$APPDIR" | cut -f1))"

# --- 6a. install on a connected hardware device (devicectl) ------------
if [ "$IS_DEVICE" -eq 1 ]; then
	DEV_ID="${IOS_DEVICE_UDID:-}"
	if [ -z "$DEV_ID" ]; then
		xcrun devicectl list devices --json-output /tmp/_devs.json >/dev/null 2>&1 || true
		DEV_ID=$(python3 - <<'PY'
import json
try:
    d = json.load(open('/tmp/_devs.json'))
    for dev in d.get('result', {}).get('devices', []):
        st = dev.get('connectionProperties', {}).get('tunnelState', '')
        if dev.get('deviceProperties', {}).get('developerModeStatus') == 'enabled' or st:
            print(dev['identifier']); break
except Exception:
    pass
PY
)
	fi
	if [ -z "$DEV_ID" ]; then
		echo "ERROR: no connected device found. Plug in the iPhone (Developer" >&2
		echo "  Mode on) or set IOS_DEVICE_UDID. devicectl list devices:" >&2
		xcrun devicectl list devices >&2 || true
		exit 1
	fi
	echo "=== installing on device $DEV_ID ==="
	xcrun devicectl device install app --device "$DEV_ID" "$APPDIR" || {
		echo "ERROR: device install failed. First install may need the developer" >&2
		echo "  trusted: on the iPhone, Settings > General > VPN & Device" >&2
		echo "  Management > (your Apple ID) > Trust. Then re-run." >&2
		exit 1; }
	echo "installed $BUNDLE_ID on device"
	if [ "$GUI" -eq 1 ]; then
		echo "=== launching on device ==="
		xcrun devicectl device process launch --device "$DEV_ID" "$BUNDLE_ID" 2>&1 | tail -3 || {
			echo "(launch via devicectl failed — tap the icon on the device)" >&2; }
		echo ""
		echo "InferNode is on the device. Watch it on the iPhone screen."
		echo "If it won't open: Settings > General > VPN & Device Management >"
		echo "  trust the developer, then tap the InferNode icon."
	fi
	exit 0
fi

# --- 6b. install on the booted simulator -------------------------------
if ! xcrun simctl list devices booted 2>/dev/null | grep -q '(Booted)'; then
	echo "No simulator booted. Boot one, then re-run:" >&2
	echo "  xcrun simctl boot 'iPhone 15'" >&2
	exit 0
fi
echo "=== installing on booted simulator ==="
xcrun simctl install booted "$BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl install booted "$APPDIR"
echo "installed $BUNDLE_ID"

# --- GUI: launch + screenshot (no PASS to assert — it's a GUI) ---------
if [ "$GUI" -eq 1 ]; then
	echo "=== launching GUI (watch it with: open -a Simulator) ==="
	xcrun simctl launch --terminate-running-process booted "$BUNDLE_ID" >/dev/null 2>&1 || true
	SHOT=${TMPDIR:-/tmp}/infernode-ios-gui.png
	echo "    booting lucifer (-c0 interpreter — give it ~30s)…"
	sleep 30
	xcrun simctl io booted screenshot "$SHOT" >/dev/null 2>&1 \
		&& echo "screenshot: $SHOT" || echo "(screenshot failed)"
	echo ""
	echo "The SDL3/Metal window is up. Lucifer won't fully render yet —"
	echo "the read-only bundle root blocks /n (writable-state work, B1.2 cont.)."
	echo "Open the Simulator to watch live:  open -a Simulator"
	exit 0
fi

if [ "$VERIFY" -eq 0 ]; then
	echo ""
	echo "Launch with console output:"
	echo "  xcrun simctl launch --console-pty booted $BUNDLE_ID"
	exit 0
fi

# --- 7. verify: launch, capture console, assert the test passed --------
echo "=== verifying (launch + assert hello_test passes) ==="
LOG=$(mktemp -t infernode-ios-verify)
# The headless app runs /tests/hello_test.dis then emu exits (which exits
# the app process), so --console-pty returns on its own; cap it anyway.
#
# A launch that started the app has its first line ("InferNode: emu_run")
# at once and the test's PASS within ten seconds. On some CI runs (master
# 86de1203 and 62ce2a6a among them) simctl wrote nothing at all for the
# whole cap, not even the "bundle: pid" it prints when it has started an
# app: it never started this one. So a launch with nothing written in
# STARTWAIT seconds is stopped and made again, up to LAUNCHES times; one
# that has started is given the whole cap. A real fault still fails: the
# last attempt's log, and what the simulator says, are printed.
#
# "Nothing written" counts simctl's own "bundle: pid" line as nothing: on
# a run of PR #1071 it printed that and then not a line of the app's for
# the whole cap, not even "InferNode: emu_run", which main_ios.m prints
# before emu starts -- the app had not run, and the launch was not made
# again because the log was not empty.
STARTWAIT=20
CAP=60
LAUNCHES=3
attempt=0
# the app has written a line of its own (anything but simctl's pid line)
appstarted() {
	grep -vqE '^[A-Za-z0-9._-]+: [0-9]+$' "$LOG" 2>/dev/null
}
while :; do
	attempt=$((attempt + 1))
	: >"$LOG"
	( exec xcrun simctl launch --console-pty --terminate-running-process booted "$BUNDLE_ID" \
		>"$LOG" 2>&1 ) &
	LAUNCH_PID=$!
	waited=0
	while kill -0 "$LAUNCH_PID" 2>/dev/null && [ "$waited" -lt "$CAP" ]; do
		if [ "$waited" -ge "$STARTWAIT" ] && ! appstarted; then
			break
		fi
		sleep 1
		waited=$((waited + 1))
	done
	kill "$LAUNCH_PID" 2>/dev/null || true
	wait "$LAUNCH_PID" 2>/dev/null || true
	if appstarted || [ "$attempt" -ge "$LAUNCHES" ]; then
		break
	fi
	echo "launch $attempt: the app wrote nothing in ${STARTWAIT}s ($(tr '\n' ' ' <"$LOG")); stopping it and launching again"
	xcrun simctl terminate booted "$BUNDLE_ID" >/dev/null 2>&1 || true
done

echo "--- captured console ---"
grep -vE '^$' "$LOG" | tail -20
echo "------------------------"
if grep -qE 'PASS|[0-9]+ passed' "$LOG"; then
	echo "VERIFY OK: hello_test ran inside the iOS app and passed."
	rm -f "$LOG"
	exit 0
else
	echo "VERIFY FAILED: expected test PASS output not found (after $attempt launch(es))." >&2
	echo "  full log: $LOG" >&2
	echo "--- simulator: booted devices, the app's container, recent crash reports ---" >&2
	xcrun simctl list devices booted >&2 2>&1 || true
	xcrun simctl get_app_container booted "$BUNDLE_ID" >&2 2>&1 || true
	ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i infernode | head -3 >&2 || true
	exit 1
fi
