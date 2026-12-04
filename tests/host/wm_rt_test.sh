#!/bin/sh
#
# wm_rt_test.sh — wm/rt, the Dis module manager (appl/wm/rt.b), under
# wm/wm with the SDL dummy driver, driven by the pointer and keyboard
# (tests/wm/rt.sh): Must compile ticked and the module written sets
# MUSTCOMPILE in the file's header, the module still runs; opened
# again the box is shown ticked, and unticked and written the file is
# the original's bytes again; a .s listing is written.  From 3E to
# 2026 "Write .dis module" opened the file read-only, wrote the flags
# into it, ignored the failure and showed them as written: the file
# never changed.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/rt.dis dis/wc.dis dis/lib/dis.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_rt_test.$$
mkdir -p "$ROOT/$T"
LOG="$ROOT/$T/log"
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
SDL_VIDEODRIVER=dummy with_timeout 150 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "bind -c /$T /tmp; wm/wm sh /tests/wm/rt.sh" \
	</dev/null >"$LOG" 2>&1 || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
r() { sed -n "s/^R $1 *//p" "$LOG" | head -1; }

# the runtime flags: the header's second operand (dis(6)), after the
# magic number's four bytes
rtflags() { od -An -tu1 -j4 -N2 "$1" | awk '{ if($1 >= 128) print ($1 - 128) * 256 + $2; else print $1 }'; }

orig=$(rtflags dis/wc.dis)
if [ ! -f "$ROOT/$T/t.dis.1" ]; then
	fail "no module written (log: $(grep -v '^R ' "$LOG" | tail -3))"
else
	one=$(rtflags "$ROOT/$T/t.dis.1")
	[ $((one & 1)) = 1 ] && [ $((one & ~1)) = $((orig & ~1)) ] &&
		pass "Must compile written: flags $orig -> $one" ||
		fail "Must compile: flags $orig -> $one"
	[ "$(r run1)" = "1 3 6" ] && pass "the module written runs" ||
		fail "run after the write: '$(r run1)'"
	if [ -f "$ROOT/$T/t.dis.2" ] && cmp -s dis/wc.dis "$ROOT/$T/t.dis.2"; then
		pass "shown ticked when opened, unticked: the original bytes"
	else
		fail "untick: flags $(rtflags "$ROOT/$T/t.dis.2" 2>/dev/null)"
	fi
fi
[ -s "$ROOT/$T/t.s" ] && grep -q '^	entry	' "$ROOT/$T/t.s" && grep -q '^	module	Wc' "$ROOT/$T/t.s" &&
	pass ".s listing written" || fail ".s listing"

if [ $failed = 0 ]; then echo "ALL PASS"; exit 0; fi
grep -v '^R ' "$LOG" | tail -20
exit 1
