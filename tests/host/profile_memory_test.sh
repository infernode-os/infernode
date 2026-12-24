#!/bin/sh
#
# profile_memory_test.sh — the main agent's memory is kept in /usr.
#
# The memory tool names /tmp/veltro/memory/0, and the login profile binds
# /usr/inferno/veltro/memory there: a snapshot takes /usr, and a board's
# /tmp is memory, emptied by every reboot, so that what its agent was
# asked to remember was gone with the power.
#
# With a home of the test's own: a memory left where it was kept before
# is moved, once, one kept in both places is the newer place's; the tool
# lists it and saves into /usr; a second boot has both; a key deleted
# stays deleted.  With no home on the host the memory stays in /tmp.
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in sh.dis veltro/tools9p.dis veltro/tools/memory.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=$(mktemp -d)
EMUPID=
trap 'rm -rf "$T"; [ -n "$EMUPID" ] && kill "$EMUPID" 2>/dev/null; true' EXIT HUP INT TERM
status=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; status=1; }

# boot out commands: a login, a tool server, and calls of the memory tool (mem)
boot() {
	HOME="$T/home" "$EMU" -c0 -r"$ROOT" /dis/sh.dis -l -c \
		"fn mem {echo \$* > /tool/memory/ctl; cat /tool/memory/ctl; echo}; /dis/veltro/tools9p.dis memory; sleep 1; $2; echo '=== DONE'" \
		</dev/null >"$1" 2>&1 &
	EMUPID=$!
	i=0
	while [ $i -lt 60 ] && ! grep -q '=== DONE' "$1"; do
		sleep 1
		i=$((i + 1))
	done
	kill "$EMUPID" 2>/dev/null
	wait "$EMUPID" 2>/dev/null
	EMUPID=
	grep -q '=== DONE' "$1" || { tail -20 "$1"; fail "$1 did not finish"; }
}

old="$T/home/.infernode/tmp/veltro/memory/0"
new="$T/home/.infernode/usr/inferno/veltro/memory"
mkdir -p "$old" "$new"
echo 'The office printer is at 10.1.2.3' > "$old/printer"
echo 'older' > "$old/both"
echo 'newer' > "$new/both"

boot "$T/1.out" "mem list; mem save dates written 9.IV.2026"
grep -q '^printer: The office printer is at 10.1.2.3$' "$T/1.out" && pass "what was kept before is listed" ||
	{ cat "$T/1.out"; fail "what was kept before is not listed"; }
grep -q '^both: newer$' "$T/1.out" && pass "a key in both places is /usr's" || fail "a key in both places is not /usr's"
[ -f "$new/printer" ] && [ ! -e "$old/printer" ] && [ ! -e "$old/both" ] && pass "it has moved to /usr" || fail "it has not moved to /usr"
[ "$(cat "$new/dates" 2>/dev/null)" = "written 9.IV.2026" ] && pass "the tool saves into /usr" ||
	{ find "$T/home/.infernode" -path '*memory*'; fail "the tool did not save into /usr"; }

boot "$T/2.out" "mem delete printer; mem list"
grep -q '^dates: written' "$T/2.out" && pass "the next boot has it" || { cat "$T/2.out"; fail "the next boot has it not"; }
boot "$T/3.out" "mem list"
grep -q '^printer' "$T/3.out" && fail "a key deleted came back" || pass "a key deleted stays deleted"
grep -q '^dates' "$T/3.out" && pass "and the rest stays" || fail "the rest is gone"

[ $status -eq 0 ] && echo "profile_memory_test: PASS"
exit $status
