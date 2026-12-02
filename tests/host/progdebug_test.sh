#!/bin/sh
# The native kernel's debugging switch (os/port/devprog.c): a Prog's
# dbgctl and heap, which stop it and read its memory, are refused unless
# the boot command line has the word progdebug, as the hosted emulator
# refuses them unless started with -D. It was refused for good: a board
# running the native kernel (a Pi) could not be debugged by anyone
# (#1322).
#
# secure() is extracted from the source and run on command lines: none,
# empty, the word alone, among others, beside tabs and a CR; words that
# only look like it (noprogdebug, progdebug=0, progdebugx) refuse; it is
# decided once, a command line changed after the first ask changing
# nothing; the console is told once when it is allowed. By the source:
# both opens ask secure(); #B/bootargs is read-only, so nothing running
# can allow it; factotum and secstore make their memory private, which
# is refused either way; nothing else in the native kernels sets SECURE.
# No emulator needed.

ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
SRCFILE=$ROOT/os/port/devprog.c
PASSED=0
FAILED=0

pass() { echo "PASS: $1"; PASSED=$((PASSED+1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED+1)); }

[ -f "$SRCFILE" ] || { echo "ERROR: $SRCFILE not found" >&2; exit 1; }
CC=$(command -v cc 2>/dev/null || command -v clang 2>/dev/null)
[ -n "$CC" ] || { echo "SKIP: no C compiler"; exit 0; }

BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM

{ echo 'static int'; awk '/^secure\(void\)/,/^}/' "$SRCFILE"; } > "$BUILD/fn.inc"
if ! grep -q '^secure(void)' "$BUILD/fn.inc"; then
	fail "devprog.c has no secure() to run: debugging is refused or allowed as SECURE was compiled"
	echo "Passed: $PASSED  Failed: $FAILED"
	exit 1
fi

cat > "$BUILD/test.c" <<'EOT'
#include <stdio.h>
#include <string.h>
#define nil ((char*)0)
static int SECURE = 1;
static char *cmd;
static int told;
static char *boardcmdline(void) { return cmd; }
static void print(char *s) { told++; fputs(s, stdout); }
#include "fn.inc"

/* argv[1]: the command line at the first ask ("-" for none); argv[2],
   if given, the command line at a second; prints the two answers and how
   often the console was told */
int
main(int argc, char **argv)
{
	int a, b;

	cmd = strcmp(argv[1], "-") == 0 ? nil : argv[1];
	a = secure();
	b = a;
	if(argc > 2){
		cmd = argv[2];
		b = secure();
		b = secure();
	}
	printf("%d %d %d\n", a, b, told);
	return 0;
}
EOT
if ! $CC -w -o "$BUILD/t" "$BUILD/test.c" 2>"$BUILD/cc.err"; then
	fail "secure() does not compile on the host"; cat "$BUILD/cc.err"
	echo "Passed: $PASSED  Failed: $FAILED"
	exit 1
fi

ask() {	# what, want ("secure allowed told"), command line(s)...
	what=$1; want=$2; shift 2
	got=$("$BUILD/t" "$@" | tail -1)
	if [ "$got" = "$want" ]; then pass "$what"; else fail "$what: got '$got', want '$want'"; fi
}
TAB=$(printf '\t'); CR=$(printf '\r')
ask "no command line: refused" "1 1 0" -
ask "an empty command line: refused" "1 1 0" ""
ask "progdebug: allowed, the console told" "0 0 1" "progdebug"
ask "progdebug among other words" "0 0 1" "console=ttyAMA0,115200 progdebug root=/dev/mmcblk0p2"
ask "progdebug beside a tab and a CR" "0 0 1" "quiet${TAB}progdebug${CR}"
ask "noprogdebug: refused" "1 1 0" "noprogdebug"
ask "progdebug=0: refused" "1 1 0" "progdebug=0"
ask "progdebugx: refused" "1 1 0" "progdebugx"
ask "xprogdebug: refused" "1 1 0" "x xprogdebug"
ask "decided once: refused stays refused" "1 1 0" "" "progdebug"
ask "decided once: allowed stays allowed, told once" "0 0 1" "progdebug" ""

# by the source
n=$(grep -c 'if(secure() || p->group->flags&Pprivatemem || omode != ORDWR)' "$SRCFILE")
if [ "$n" -eq 2 ]; then pass "heap and dbgctl both ask secure()"; else fail "heap and dbgctl both ask secure(): $n do"; fi
others=$(grep -rln 'SECURE' "$ROOT/os" --include='*.c' --include='*.h' | grep -v 'os/port/devprog.c$')
if [ -z "$others" ]; then pass "nothing else in the native kernels sets SECURE"; else fail "SECURE set elsewhere: $others"; fi
ro=1
for f in "$ROOT"/os/*/devboot.c; do
	grep -q '"bootargs",.*0444' "$f" || ro=0
	awk '/^bootwrite\(/,/^}/' "$f" | grep -q 'error(Eperm)' || ro=0
done
if [ $ro -eq 1 ]; then pass "#B/bootargs is read-only: nothing running can allow it"; else fail "#B/bootargs can be written"; fi
pv=1
for f in "$ROOT/appl/cmd/auth/factotum/factotum.b" "$ROOT/appl/lib/secstore.b"; do
	grep -q '"private"' "$f" || pv=0
done
if [ $pv -eq 1 ]; then pass "factotum and secstore make their memory private (refused either way)"; else fail "factotum or secstore no longer private"; fi

echo "Passed: $PASSED  Failed: $FAILED"
[ $FAILED -eq 0 ]
