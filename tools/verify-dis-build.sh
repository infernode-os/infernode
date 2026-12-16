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
# Exit codes:
#   0  — the build produced everything the manifest lists
#   1  — modules missing, or dis/ holding a piece a bridge holds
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

# Every tree with a DISBIN under dis/, acme/dis/, xenith/dis/ or bridge/.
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
# And bridge/: each bridge's tree, bridge/<name>/dis, which boot unions
# over /dis where the image carries it (bridge(6)).  appl/bridge builds
# them; a missing piece of one fails as a missing dis file does.
built="$ROOT/.dis-built-$$.txt"
want="$ROOT/.dis-want-$$.txt"
find dis acme/dis xenith/dis bridge -name '*.dis' -type f 2>/dev/null | sed 's|^\./||' | sort > "$built"
# Sort the manifest here too rather than trusting its committed order: a line
# added in the wrong place should be a harmless diff, not a CI failure.
sort "$MANIFEST" > "$want"

# A name in dis/ that a bridge holds is the core's copy of a piece that
# moved into the bridge: it comes first in boot's union, so a machine
# with no bridge still speaks it.  appl/bridge's install removes such
# copies; one still here fails.
shadow=$(find bridge -type f -path 'bridge/*/dis/*' 2>/dev/null | sed 's|^bridge/[^/]*/||' | while read r; do [ -e "$r" ] && echo "$r"; done || true)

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
if [ -n "$shadow" ]; then
	echo "" >&2
	echo "dis/ holds what a bridge holds (the core would still speak it):" >&2
	echo "$shadow" | sed 's/^/    /' >&2
	echo "  appl/bridge's mk install removes these; remove them or rerun it." >&2
	rc=1
fi
if [ -n "$extra" ]; then
	echo "note: built but not listed in tools/dis-manifest.txt:"
	echo "$extra" | sed 's/^/    /'
	echo "  If these are meant to ship, add them to the manifest."
fi
[ "$rc" = 0 ] || exit "$rc"

echo "OK: the build produced all $(wc -l < "$MANIFEST" | tr -d ' ') modules the manifest lists"
