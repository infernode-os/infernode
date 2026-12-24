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
#   2. By the source: AssetExtractor.kt records every file it writes,
#      removes the stale ones and writes the record before the marker
#      that says the extraction is done.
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
order=$(echo "$body" | grep -n -e 'copyAssetTree(' -e 'ExtractedTree.removeStale(root, shipped)' -e 'ExtractedTree.writeManifest(root, shipped)' -e 'marker.createNewFile()' | sed 's/^[0-9]*:[ 	]*//' | cut -d'(' -f1 | tr '\n' ' ')
if [ "$order" = "copyAssetTree ExtractedTree.removeStale ExtractedTree.writeManifest marker.createNewFile " ]; then
	pass "AssetExtractor copies, removes the stale files, records, then marks the extraction done"
else
	fail "AssetExtractor's order: $order"
fi
leaf=$(awk '/private fun copyAssetTree/,/^    }/' "$K")
if echo "$leaf" | awk '/children.isEmpty\(\)/,/return/' | grep -q 'shipped.add(rel)' &&
   echo "$leaf" | grep -q 'copyAssetTree(am, childSrc, File(dst, child), if (rel.isEmpty()) child else "$rel/$child", shipped)'; then
	pass "every file written is recorded by its path in the tree"
else
	fail "copyAssetTree does not record each file it writes"
fi

[ $failed = 0 ] && { echo "android extract: ALL PASS"; exit 0; }
echo "android extract: FAILED"; exit 1
