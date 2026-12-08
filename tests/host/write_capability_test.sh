#!/bin/bash
#
# tests/host/write_capability_test.sh
#
# The agent's tools write only where they are granted
# (appl/veltro/tools/write.b, edit.b and exec, each through a real
# tools9p): no write or edit without an rw grant or through an `ro` one,
# exec's writes to support trees not kept, the trusted name space
# manifest unchanged, generic writes confined to the activity's scratch
# and `..` out of it refused.
#
# Each case came with a fix: write and edit did not enforce grants
# (#331), exec wrote through an ro grant (#374), tools could change the
# name space manifest (#414), and a path through `scratch/..` escaped to
# the shared workspace (#430). exec's probe is
# tests/exec_ro_write_probe.b; its support trees are /lib/veltro,
# /lib/certs and /dis/veltro.
#

set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
CANARY="$ROOT/lib/veltro/write-capability-canary"
PROBE="$ROOT/dis/veltro/exec_ro_write_probe.dis"
SUPPORT_CANARIES=(
	"$ROOT/lib/veltro/exec-support-canary"
	"$ROOT/lib/certs/exec-support-canary"
	"$ROOT/dis/veltro/exec-support-canary"
)
trap 'rm -f "$CANARY" "$PROBE" "$ROOT/tmp/veltro/scratch/77/private" "$ROOT/tmp/veltro/escape" "${SUPPORT_CANARIES[@]}"' EXIT

[[ -x "$EMU" ]] || { echo "ERROR: emu not found at $EMU" >&2; exit 1; }

timeout 30 "$EMU" -r"$ROOT" /dis/sh.dis -c \
	'limbo -I module -o dis/veltro/exec_ro_write_probe.dis tests/exec_ro_write_probe.b' \
	</dev/null >/tmp/exec-ro-write-probe-build.log 2>&1
rc=$?
emu_timeout_ok "$rc" || { cat /tmp/exec-ro-write-probe-build.log; exit 1; }
[[ -s "$PROBE" ]] || { cat /tmp/exec-ro-write-probe-build.log; echo "ERROR: failed to build $PROBE"; exit 1; }

runemu() {
	local command="$1"
	local log
	log=$(mktemp)
	timeout 12 "$EMU" -r"$ROOT" /dis/sh.dis -c \
		"path=(/dis/veltro /dis/cmd /dis .); $command" \
		</dev/null >"$log" 2>&1
	local rc=$?
	OUTPUT=$(cat "$log")
	rm -f "$log"
	emu_timeout_ok "$rc"
}

echo original >"$CANARY"
runemu "tools9p write edit & sleep 2; echo /lib/veltro/write-capability-canary changed > /tool/write/run; sleep 2; cat /tool/write/run; echo /lib/veltro/write-capability-canary original changed-edit > /tool/edit/run; sleep 2; cat /tool/edit/run; echo HOST; cat /lib/veltro/write-capability-canary"
denials=$(grep -o "not covered by an rw path grant" <<<"$OUTPUT" | wc -l | tr -d ' ')
[[ $denials -ge 2 ]] || { echo "FAIL: ungranted write/edit were not both denied"; exit 1; }
grep -q '^original$' <<<"$OUTPUT" || { echo "FAIL: ungranted write/edit changed parent file"; exit 1; }
echo "PASS: ungranted write and edit are read-only"

echo original >"$CANARY"
runemu "tools9p -p /lib/veltro:ro write & sleep 2; echo /lib/veltro/write-capability-canary changed > /tool/write/run; sleep 2; cat /tool/write/run; echo HOST; cat /lib/veltro/write-capability-canary"
grep -q "is read-only" <<<"$OUTPUT" || { echo "FAIL: ro write was not denied"; exit 1; }
grep -q '^original$' <<<"$OUTPUT" || { echo "FAIL: ro write changed parent file"; exit 1; }
echo "PASS: explicit ro grant is enforced"

echo original >"$CANARY"
runemu "tools9p -p /lib/veltro:ro exec & sleep 2; echo '/dis/veltro/exec_ro_write_probe.dis /lib/veltro/write-capability-canary' > /tool/exec/run; sleep 3; cat /tool/exec/run; echo HOST; cat /lib/veltro/write-capability-canary"
grep -q '^original$' <<<"$OUTPUT" || { echo "FAIL: exec mutated an ro path grant"; echo "$OUTPUT"; exit 1; }
echo "PASS: exec cannot write through an ro path grant"

for target in /lib/veltro/exec-support-canary /lib/certs/exec-support-canary /dis/veltro/exec-support-canary; do
	host="$ROOT${target}"
	rm -f "$host"
	runemu "tools9p exec & sleep 2; echo '/dis/veltro/exec_ro_write_probe.dis $target' > /tool/exec/run; sleep 3; cat /tool/exec/run; echo DONE"
	grep -q '^DONE$' <<<"$OUTPUT" || { echo "FAIL: exec support-tree probe did not complete for $target"; echo "$OUTPUT"; exit 1; }
	[[ ! -e "$host" ]] || { echo "FAIL: exec persisted write to support tree $target"; echo "$OUTPUT"; exit 1; }
done
echo "PASS: exec support-tree writes are ephemeral or denied"

runemu "rm -f /tmp/veltro/.ns/manifest; tools9p exec & sleep 2; echo '/dis/veltro/exec_ro_write_probe.dis /tmp/veltro/.ns/manifest' > /tool/exec/run; sleep 3; cat /tool/exec/run; echo MANIFEST; cat /tmp/veltro/.ns/manifest"
if grep -q '^WROTE /tmp/veltro/.ns/manifest' <<<"$OUTPUT" || grep -q '^changed$' <<<"$OUTPUT"; then
	echo "FAIL: exec mutated trusted namespace manifest"; echo "$OUTPUT"; exit 1
fi
echo "PASS: exec cannot mutate trusted namespace manifest"

rm -f "$ROOT/tmp/veltro/escape"
runemu "tools9p -a 77 write edit & sleep 2; echo /tmp/veltro/scratch/../escape escaped > /tool/write/run; sleep 2; cat /tool/write/run; echo /tmp/veltro/scratch/../escape original escaped-edit > /tool/edit/run; sleep 2; cat /tool/edit/run; echo ESCAPE; cat /tmp/veltro/escape >[2] /dev/null; echo DONE"
denials=$(grep -o "invalid path: dot path component" <<<"$OUTPUT" | wc -l | tr -d ' ')
[[ $denials -ge 2 ]] || { echo "FAIL: scratch traversal write/edit were not both denied"; echo "$OUTPUT"; exit 1; }
if grep -q '^escaped' <<<"$OUTPUT" || [[ -e "$ROOT/tmp/veltro/escape" ]]; then
	echo "FAIL: scratch traversal escaped into shared workspace"; echo "$OUTPUT"; exit 1
fi
echo "PASS: scratch traversal cannot escape private workspace"

runemu "tools9p -a 77 write & sleep 2; echo /tmp/veltro/shared-root denied > /tool/write/run; sleep 2; cat /tool/write/run; echo /tmp/veltro/scratch/private allowed > /tool/write/run; sleep 2; cat /tool/write/run; echo SCRATCH; cat /tmp/veltro/scratch/77/private"
grep -q "not covered by an rw path grant" <<<"$OUTPUT" || { echo "FAIL: shared workspace root write was not denied"; exit 1; }
grep -q '^allowed$' <<<"$OUTPUT" || { echo "FAIL: activity scratch write did not succeed"; exit 1; }
echo "PASS: generic writes are confined to activity scratch"
