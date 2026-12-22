#!/bin/sh
#
# verify-dis-build.sh — build the runtime tree and check nothing is missing.
#
# dis/ is not tracked: it is a build product, like emu/*/o.emu.  A release
# ships it because the CI job that packages the release builds it first.
#
# Untracking removes the drift problem (bytecode can no longer be stale
# relative to its source, because it is always freshly compiled) and
# replaces it with a quieter one: a module dropped from an mkfile's TARG
# simply stops existing, and nothing says so until something fails to load
# at runtime.  That is not hypothetical — 45 modules were in this state and
# only kept working because their bytecode happened to be committed.
#
# So the set of files the build must produce is itself tracked, as
# tools/dis-manifest.txt.  ~960 lines of text instead of ~960 binaries:
# a module appearing or disappearing is a reviewable diff.
#
# Adding a module: build it, then add its path to the manifest in the same
# commit.  Removing one: delete both.  The diff should say what you meant.
#
# A MISSING module fails the check: something the product needs stopped
# being built.  An EXTRA one is only reported.  That asymmetry is
# deliberate -- extras are usually a local scratch build or a step that
# compiles something on the side (release.yml compiles the test-framework
# self-test into dis/lib/), and with bytecode no longer committable, a
# stray file cannot be published by accident the way a stale one could.
#
# One place is not free to hold extras: dis/lib/crypt/{group,sig,suite,
# proto}, the core's directories.  What a protocol speaks is what they
# hold (legacy(2)), so a piece there that the manifest does not list
# there fails the check.  The legacy pieces are built to dis/legacy/crypt;
# a tree built before they had it keeps them in the core's directories
# until an install of appl/lib/crypt/legacy takes them out.
#
# Exit codes:
#   0  — the build produced everything the manifest lists
#   1  — modules missing, or a piece in the core's directories that the
#        manifest does not list there
#   2  — setup error (wrong directory, missing toolchain, build failure)
#
set -e

# comm(1) requires both inputs in the same collation order, and sort(1)
# collates differently by locale -- a manifest generated under en_GB and
# compared under the C locale on a CI runner fails with
# "comm: file 1 is not in sorted order".  Pin both ends to C.
LC_ALL=C
export LC_ALL

ROOT=$(cd "$(dirname "$0")/.." && pwd)

# Windows (Git Bash/MSYS2): mk.exe and limbo.exe are native Windows programs.
# They need ROOT as C:/..., not /c/...; MSYS must not rewrite the /dis/...
# arguments mk passes them; and mk.exe runs its recipes with $MKSH, which it
# does not quote, so it must be a POSIX sh whose path has no spaces (the 8.3
# short form of Git's sh.exe).  mkconfig maps MINGW*/MSYS* to SYSHOST=Nt.
case $(uname -s) in
MINGW*|MSYS*|CYGWIN*)
	ROOT=$(cd "$ROOT" && pwd -W)
	MSYS_NO_PATHCONV=1
	export MSYS_NO_PATHCONV
	if [ -z "$MKSH" ]; then
		MKSH=$(cygpath -d "$(command -v sh)")
		export MKSH
	fi
	;;
esac
export ROOT
cd "$ROOT"

MANIFEST="$ROOT/tools/dis-manifest.txt"

if [ ! -f mkconfig ] || [ ! -f "$MANIFEST" ]; then
	echo "verify-dis-build: run from an InferNode checkout" >&2
	exit 2
fi

if ! command -v mk >/dev/null 2>&1 || ! command -v limbo >/dev/null 2>&1; then
	echo "verify-dis-build: mk and limbo must be on PATH" >&2
	echo "  build them first:  SYSTARG=\$(uname -s) OBJTYPE=<arch> ./makemk.sh" >&2
	echo "  then add:          \$ROOT/\$SYSHOST/\$OBJTYPE/bin" >&2
	exit 2
fi

# Every tree with a DISBIN under dis/, acme/dis/ or xenith/dis/.
# appl/mpeg and appl/veltro are NOT in appl/mkfile's DIRS, so
# `cd appl && mk install` does not reach them.  Listed explicitly rather
# than left to be rediscovered by whoever hits it next.
DIRS="appl appl/mpeg appl/veltro tests"

echo "verify-dis-build: building the runtime tree"
for d in $DIRS; do
	if ! (cd "$d" && mk install) > "$ROOT/.dis-build-$$.log" 2>&1; then
		echo "verify-dis-build: build failed in $d" >&2
		grep -E '\.b:[0-9]+:' "$ROOT/.dis-build-$$.log" | grep -v 'warning:' >&2 || true
		rm -f "$ROOT/.dis-build-$$.log"
		exit 2
	fi
	rm -f "$ROOT/.dis-build-$$.log"
done

# Scope: dis/ (the runtime) and the editors' own command directories,
# acme/dis/ and xenith/dis/ (what a tag runs: win, Mail, Agent and the
# rest).  Each editor binds its directory before /dis at startup, as
# upstream Inferno's acme does; releases stage all three.
built="$ROOT/.dis-built-$$.txt"
want="$ROOT/.dis-want-$$.txt"
find dis acme/dis xenith/dis -name '*.dis' -type f 2>/dev/null | sed 's|^\./||' | sort > "$built"
# Sort the manifest here too rather than trusting its committed order: a line
# added in the wrong place should be a harmless diff, not a CI failure.
sort "$MANIFEST" > "$want"

missing=$(comm -23 "$want" "$built")
extra=$(comm -13 "$want" "$built")
rm -f "$built" "$want"

rc=0
if [ -n "$missing" ]; then
	echo "" >&2
	echo "the build did not produce these, but the manifest lists them:" >&2
	echo "$missing" | sed 's/^/    /' >&2
	echo "" >&2
	echo "  A module is usually missing because it is not in its mkfile TARG." >&2
	echo "  If it was removed on purpose, drop its line from" >&2
	echo "  tools/dis-manifest.txt in the same commit." >&2
	rc=1
fi
incore=$(echo "$extra" | grep -E '^dis/lib/crypt/(group|sig|suite|proto)/' || true)
if [ -n "$incore" ]; then
	echo "" >&2
	echo "the core's directories hold pieces the manifest does not list there:" >&2
	echo "$incore" | sed 's/^/    /' >&2
	echo "" >&2
	echo "  dis/lib/crypt/{group,sig,suite,proto} as built is the core, and a" >&2
	echo "  protocol speaks what it holds.  A legacy piece belongs in" >&2
	echo "  dis/legacy/crypt (appl/lib/crypt/legacy); a new core piece is" >&2
	echo "  added to /lib/sh/core and to tools/dis-manifest.txt together." >&2
	rc=1
fi
if [ -n "$extra" ]; then
	echo "note: built but not listed in tools/dis-manifest.txt:"
	echo "$extra" | sed 's/^/    /'
	echo "  If these are meant to ship, add them to the manifest."
fi
[ "$rc" = 0 ] || exit "$rc"

echo "OK: the build produced all $(wc -l < "$MANIFEST" | tr -d ' ') modules the manifest lists"
