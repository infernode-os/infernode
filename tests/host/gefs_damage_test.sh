#!/bin/sh
#
# gefs_damage_test.sh -- a damaged disk, or one that fails, is never taken
# for a good one by disk/gefs: what it serves is what was written, or an
# error; its server and its check end by themselves, and not broken; and
# a check that says ok is of a disk whose files can all be read.
#
# gefs_damage.py makes the cases, each from its seed: a bit of a block
# flipped, a block zeroed or with another's contents, of each kind of
# block there is; and, by a shim preloaded into emu (Linux, with a C
# compiler), a block that cannot be read, and a write that fails or is
# cut short, after which the disk must still have all that was synced.
#
# GEFS_CASES cases (default 40), with seeds from GEFS_SEED (default 1).

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "gefs_damage_test: SKIP (no emu)"; exit 77; }
[ -f "$ROOT/dis/disk/gefs.dis" ] || { echo "gefs_damage_test: SKIP (no dis/disk/gefs.dis)"; exit 77; }
command -v python3 >/dev/null || { echo "gefs_damage_test: SKIP (no python3)"; exit 77; }

here=$(cd "$(dirname "$0")" && pwd)
dir=$(mktemp -d "$ROOT/.gefsdamage.XXXXXX")
trap 'rm -rf "$dir"' EXIT
python3 -I "$here/gefs_damage.py" "$ROOT" "$EMU" "$dir" "${GEFS_SEED:-1}" "${GEFS_CASES:-40}"
