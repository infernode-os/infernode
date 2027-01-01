#!/bin/sh
#
# An Android upgrade takes out of the extracted tree what the new APK no
# longer ships.  The app writes its assets over filesDir/inferno-root
# file by file; before this a file an earlier APK shipped stayed for
# good, and /dis/lib/crypt/{group,sig,suite}, /dis/auth/proto and
# /dis/veltro/tools are read by listing: a cryptographic piece moved out
# of the core (the legacy pieces, #1478) was still offered by every
# upgraded phone.
#
#   1. ExtractedTree.java (no Android class in it) on this host's JVM,
#      driven as AssetExtractor drives it (android_extract/ExtractCheck.java):
#      over a tree with no record, dis/ is cleaned of what the APK does
#      not have and nothing else is touched; with a record, the files the
#      app shipped and no longer does are removed and no others; nothing
#      under usr/ or tmp/, nothing outside the tree, nothing through a
#      link, no directory that still holds files.
#      A record with nothing in it, or that cannot be read, is no
#      record (it turned cleaning off, for good); the record and the
#      mark are forced to the disk before they are renamed into place;
#      which install a tree is of is the mark's text, compared for
#      equality (it was the mark's time against the install's, so a
#      clock once ahead had every later upgrade passed over); a file of
#      the APK's is renamed into place, not written over where it is.
#   2. By the source: AssetExtractor.kt records every file it writes,
#      removes the stale ones and writes the record before the mark
#      that says the extraction is done; it asks ExtractedTree whether
#      the tree is this install's and reads no file's time; one caller
#      runs it at a time; it is the app's only extractor (the headless
#      activity had a copy); and that activity is exported by the debug
#      build's manifest alone.
#
# NOT run here: the APK, and so AssetExtractor.kt itself (Kotlin, the
# Android SDK).  Part 1 skips with no javac.  No emulator needed.
#
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
J=$ROOT/android-app/app/src/main/java/io/infernode
failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }

if grep -q '^import android\|^import androidx' "$J/ExtractedTree.java"; then
	fail "ExtractedTree.java uses an Android class: it cannot be run on a host"
fi

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
	T=$(mktemp -d "${TMPDIR:-/tmp}/androidextract.XXXXXX")
	trap 'rm -rf "$T"' EXIT
	mkdir -p "$T/classes" "$T/work"
	if javac -Xlint:-options -d "$T/classes" "$J/ExtractedTree.java" "$ROOT/tests/host/android_extract/ExtractCheck.java" 2>"$T/javac.err"; then
		java -cp "$T/classes" ExtractCheck "$T/work" >"$T/out" 2>"$T/java.err"
		rc=$?
		grep -e '^PASS' -e '^FAIL' "$T/out"
		[ $rc = 0 ] || { fail "ExtractCheck (exit $rc)"; grep -v '^Picked up' "$T/java.err" | sed 's/^/    /'; }
	else
		fail "ExtractedTree.java does not compile"; grep -v '^Picked up' "$T/javac.err" | sed 's/^/    /'
	fi
else
	echo "SKIP: no javac: ExtractedTree not run"
fi

# 2. the extractor uses it, in order
K=$J/AssetExtractor.kt
body=$(awk '/fun extractInfernoRootIfNeeded/,/^    }/' "$K")
order=$(echo "$body" | grep -n -e 'ExtractedTree.upToDate(root, stamp)' -e 'copyAssetTree(' -e 'ExtractedTree.removeStale(root, shipped)' -e 'ExtractedTree.writeManifest(root, shipped)' -e 'ExtractedTree.writeStamp(root, stamp)' | sed 's/^[0-9]*:[ 	]*//;s/^if (//' | cut -d'(' -f1 | tr '\n' ' ')
if [ "$order" = "ExtractedTree.upToDate copyAssetTree ExtractedTree.removeStale ExtractedTree.writeManifest ExtractedTree.writeStamp " ]; then
	pass "AssetExtractor asks whether the tree is this install's, copies, removes the stale files, records, then marks the extraction done"
else
	fail "AssetExtractor's order: $order"
fi
if grep -q -e 'lastModified' -e 'currentTimeMillis' "$K"; then
	fail "AssetExtractor decides by a file's time or the clock"
elif echo "$body" | grep -q 'catch (e: Exception) { null }'; then
	pass "AssetExtractor reads no file's time, and a package that cannot be asked means extract"
else
	fail "AssetExtractor: what a failed getPackageInfo means was not found"
fi
if awk '/^object AssetExtractor/,0' "$K" | grep -B1 'fun extractInfernoRootIfNeeded' | grep -q '@Synchronized'; then
	pass "one caller extracts at a time"
else
	fail "extractInfernoRootIfNeeded is not @Synchronized"
fi
n=$(grep -l 'fun copyAssetTree' "$J"/*.kt "$J"/*.java 2>/dev/null | wc -l | tr -d ' ')
if [ "$n" = 1 ] && ! grep -q 'FileOutputStream' "$K" "$J/InfernodeActivity.kt" && grep -q 'AssetExtractor.extractInfernoRootIfNeeded(this)' "$J/InfernodeActivity.kt"; then
	pass "the app has one extractor, and no file of the tree is written over in place"
else
	fail "copyAssetTree is in $n files, or a FileOutputStream still writes the tree"
fi

# the headless activity (emu on sh, no login screen): not exported but by a debug build
M=$ROOT/android-app/app/src/main/AndroidManifest.xml
exported() {	# exported <manifest> <activity>: the activity's android:exported there
	python3 - "$1" "$2" <<'PYEOF'
import sys, xml.etree.ElementTree as ET
A = '{http://schemas.android.com/apk/res/android}'
try:
	root = ET.parse(sys.argv[1]).getroot()
except Exception as e:
	print('unreadable'); sys.exit(0)
for a in root.iter('activity'):
	if a.get(A + 'name') == sys.argv[2]:
		print(a.get(A + 'exported', 'unset')); sys.exit(0)
print('absent')
PYEOF
}
if command -v python3 >/dev/null 2>&1; then
	main=$(exported "$M" .InfernodeActivity)
	rel=$(exported "$ROOT/android-app/app/src/release/AndroidManifest.xml" .InfernodeActivity)
	dbg=$(exported "$ROOT/android-app/app/src/debug/AndroidManifest.xml" .InfernodeActivity)
	if [ "$main" = false ] && [ "$rel" = absent ] && [ "$dbg" = true ]; then
		pass "the headless activity is exported by the debug build alone"
	else
		fail "the headless activity's android:exported: main $main, release $rel, debug $dbg"
	fi
else
	echo "SKIP: no python3: the manifests not read"
fi

leaf=$(awk '/private fun copyAssetTree/,/^    }/' "$K")
if echo "$leaf" | awk '/children.isEmpty\(\)/,/return/' | grep -q 'shipped.add(rel)' &&
   echo "$leaf" | grep -q 'copyAssetTree(am, childSrc, root, File(dst, child), if (rel.isEmpty()) child else "$rel/$child", shipped)' &&
   echo "$leaf" | grep -q 'ExtractedTree.install(input, root, dst)'; then
	pass "every file written is recorded by its path in the tree"
else
	fail "copyAssetTree does not record each file it writes"
fi

[ $failed = 0 ] && { echo "android extract: ALL PASS"; exit 0; }
echo "android extract: FAILED"; exit 1
