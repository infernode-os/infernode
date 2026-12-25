#!/bin/sh
#
# acme_edit_test.sh — Acme's sam command language, end to end through a
# window's edit file: tests/inferno/xenith_edit_test.sh, which Xenith
# runs too, in an Acme started with it as a dump file's command, as only
# Acme's own commands see its files. Runs on a headless emulator: its
# in-memory screen (-g) is enough.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/acme.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/acme_edit_test.$$
mkdir -p "$ROOT/$T"
LOG="$ROOT/$T/log"
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
{
	printf '/\n\n\n%11d \n' 0
	printf 'e%11d %11d %11d %11d %11d \n' 0 0 0 0 0
	printf '\n/\nsh /%s/run\n' "$T"
} > "$T/dump"
echo "sh /tests/inferno/xenith_edit_test.sh >'#c/cons' >[2=1]; echo halt >'#c/sysctl'" > "$T/run"
with_timeout 90 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x700 -r"$ROOT" \
	/dis/sh.dis -c "wm/wm acme -c 1 -l /$T/dump" </dev/null >"$LOG" 2>&1 || true

if grep -q '^ALL PASS' "$LOG"; then
	grep '^PASS' "$LOG"
	echo "ALL PASS"
	exit 0
fi
cut -c1-200 "$LOG" | tail -80
echo "FAIL: acme_edit_test"
exit 1
