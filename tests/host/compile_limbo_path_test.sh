#!/bin/sh
# tools/compile-limbo.sh: where it would install a module, found from the
# PATH constant of the module the file implements, with -n (dry run: no
# compiler run, nothing written).
#
# The declaration was looked for only in the .b, so a module declared in
# a .m was skipped ("no IMPLEMENT or PATH constant"): appl/acme/acme.b
# implements Acme, declared in appl/acme/acme.m, which it includes by way
# of common.m.  983 of the 993 .b files under appl/ were skipped; 665 are
# now, nearly all commands whose module declares no PATH.
#
# In the tree: acme.b to dis/acme.dis (a .m included by a .m beside it);
# lucictx.b to dis/lucictx.dis (PATH in the .b itself); writegif.b to
# dis/lib/writegif.dis (module/imagefile.m, WRITEGIFPATH and no PATH);
# remap24.b and scidct.b to their own .dis, not remap.dis or fltidct.dis
# (appl/mpeg/mpegio.m lists one path per implementation; FPATH is not
# PATH); a command with no PATH skipped.  In files of the test's own: an
# adt inside the module before PATH, a module of another name with a
# PATH first, and an include absent from the tree.
# No emulator needed.

ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
ROOT=$(CDPATH= cd -- "$ROOT" && pwd)
PASSED=0
FAILED=0

pass() { echo "PASS: $1"; PASSED=$((PASSED+1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED+1)); }

CL=$ROOT/tools/compile-limbo.sh
if [ ! -f "$CL" ]; then
	echo "ERROR: $CL not found" >&2
	exit 1
fi
if ! command -v bash >/dev/null 2>&1; then
	echo "SKIP: no bash"
	exit 0
fi

# expect SOURCE WANT: SOURCE would install to $ROOT/WANT
expect() {
	out=$(cd "$ROOT" && bash "$CL" -n "$1" 2>&1)
	if [ "$out" = "WOULD $1 -> $ROOT/$2" ]; then
		pass "$1 -> $2"
	else
		fail "$1: wanted $2, got: $out"
	fi
}

# skipped SOURCE REASON: SOURCE skipped, saying REASON
skipped() {
	out=$(cd "$ROOT" && bash "$CL" -n "$1" 2>&1)
	rc=$?
	case "$out" in
	*WOULD*)
		fail "$1: not skipped: $out" ;;
	*"$2"*"skipping"*)
		if [ $rc -eq 0 ]; then pass "$1 skipped: $2"; else fail "$1: skipped, exit $rc"; fi ;;
	*)
		fail "$1: wanted skip ($2), got: $out" ;;
	esac
}

expect appl/acme/acme.b dis/acme.dis
expect appl/cmd/lucictx.b dis/lucictx.dis
expect appl/lib/writegif.b dis/lib/writegif.dis
expect appl/mpeg/remap24.b dis/mpeg/remap24.dis
expect appl/mpeg/scidct.b dis/mpeg/scidct.dis
skipped appl/cmd/ls.b "has no PATH constant"
# A TLS piece is loaded from a directory by whatever name it has there:
# its mkfile says which tree it is installed in (the core's /dis, or a
# bridge's), and nothing here may put a bridge's piece in dis/.
skipped appl/bridge/web/crypt/group/x25519.b "none of them this file's"
skipped appl/bridge/cnsa1/crypt/suite/ecdhe-rsa-aes-256-gcm-sha384.b "none of them this file's"
skipped appl/lib/crypt/sig/ecdsa-p384-sha384.b "none of them this file's"

# Files of the test's own, in a directory beside nothing in the tree.
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sub"
cat > "$T/inner.b" <<'B'
implement Inner;
include "sys.m";
include "nosuch-compile-limbo-test.m";
include "sub/two.m";
B
cat > "$T/sub/two.m" <<'M'
include "one.m";
M
# one.m is found against the .b's directory, as limbo finds it
cat > "$T/one.m" <<'M'
Innerx: module { PATH: con "/dis/wrong-innerx.dis"; };
Inner: module
{
	Pt: adt {
		x, y: int;
	};
	# a comment with a } in it
	FPATH: con "/dis/wrong-fpath.dis";
	PATH: con "/dis/test/inner.dis";
};
M
out=$(bash "$CL" -n "$T/inner.b" 2>&1)
if [ "$out" = "WOULD $T/inner.b -> $ROOT/dis/test/inner.dis" ]; then
	pass "nested include, adt and comment before PATH, FPATH and Innerx ignored"
else
	fail "own files: got: $out"
fi

cat > "$T/self.b" <<'B'
implement Self;
include "sys.m";
Self: module
{
	PATH:	con	"/dis/test/self.dis";
	init:	fn(nil: ref Draw->Context, nil: list of string);
};
B
out=$(bash "$CL" -n "$T/self.b" 2>&1)
if [ "$out" = "WOULD $T/self.b -> $ROOT/dis/test/self.dis" ]; then
	pass "PATH in the .b itself"
else
	fail "self.b: got: $out"
fi

echo ""
echo "compile_limbo_path: $PASSED passed, $FAILED failed"
[ $FAILED -eq 0 ]
