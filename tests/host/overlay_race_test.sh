#!/bin/sh
#
# overlay_race_test.sh — an activity's overlay is not set aside under
# its own calls (tests/tools9p/overlay.sh): forty-eight writes and as
# many listings into one granted folder, eight at a time, leave every
# file staged, visible to a later call, and no overlay "kept" as an
# earlier session's.  Each call rewrote the overlay's .cowmeta (cowfs's
# basepath, nsconstruct's boot stamp) by create and write, changed or
# not; a call reading it between the two found no stamp and set the
# overlay aside: an agent's files vanished mid-task (a philosophy
# agent's problem directory, twice in one run).
#
set -e
. "$(dirname "$0")/common.sh"
set -u
[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/veltro/tools9p.dis" ] || { echo "SKIP: tools9p not built"; exit 77; }
T=tmp/overlay_race_test.$$
mkdir -p "$ROOT/$T"
W=usr/overlay_race.$$
mkdir -p "$ROOT/$W"
trap '[ -n "${KEEP:-}" ] || rm -rf "$ROOT/$T" "$ROOT/$W"' EXIT
cd "$ROOT"
with_timeout 120 "$EMU" -r"$ROOT" /dis/sh.dis -c "bind -c /$T /tmp; /tests/tools9p/overlay.sh /$W" \
	</dev/null >"$ROOT/$T/log" 2>&1 || true
grep -q '^R done' "$ROOT/$T/log" || { echo "FAIL: the driver did not finish"; tail -20 "$ROOT/$T/log"; exit 1; }
failed=0
n=$(grep -c ' f[0-9]_[0-9]$' "$ROOT/$T/r.list" || true)
if [ "$n" -eq 48 ]; then
	echo "PASS: all 48 files staged and listed by a later call"
else
	echo "FAIL: $n of 48 files listed: $(tr '\n' ' ' < "$ROOT/$T/r.list")"; failed=1
fi
if grep -q '^kept-' "$ROOT/$T/r.cow" || grep -q 'earlier session\|restriction failed' "$ROOT/$T/r.tools9p" "$ROOT/$T/log"; then
	echo "FAIL: an overlay was set aside under its own calls: $(tr '\n' ' ' < "$ROOT/$T/r.cow")"
	grep 'earlier session' "$ROOT/$T/log" "$ROOT/$T/r.tools9p" 2>/dev/null | head -3
	failed=1
else
	echo "PASS: no overlay set aside as an earlier session's"
fi
exit $failed
