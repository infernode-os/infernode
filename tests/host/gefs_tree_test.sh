#!/bin/sh
#
# gefs_tree_test.sh -- gefs's tree keeps what is put in it, through fills
# and mass removes that make it grow, merge and empty whole branches.
#
# It did not: a pivot whose only child was emptied was dropped with the
# messages it had just taken from its parent, so that files made beside
# many being removed were lost, and the check said ok. An hour or so of
# gefs_soak.py found it; seeds 4 and 7 here lose a key within 30000 ops.
#
# gefs_tree.b, put with gefs's own source, compares it with a model: with
# its 16 KB blocks, and with 4 KB ones, for a tree of more levels.
#
# And the check says so when a directory's name is lost.
#
# GEFS_OPS operations (default 32000) for each of GEFS_SEEDS.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "gefs_tree_test: SKIP (no emu)"; exit 77; }
[ -x "$LIMBO" ] || { echo "gefs_tree_test: SKIP (no limbo)"; exit 77; }

here=$(cd "$(dirname "$0")" && pwd)
dir=$(mktemp -d "$ROOT/.gefstree.XXXXXX")
trap 'rm -rf "$dir"' EXIT
n=/${dir##*/}
fail=0
for lg in 14 12; do
	mkdir "$dir/$lg"
	cp "${GEFS_SRC:-$ROOT/appl/cmd/disk/gefs}"/*.b "$dir/$lg"
	sed 's/^init(nil: ref Draw->Context/gefsinit(nil: ref Draw->Context/' "$dir/$lg/gefs.b" > "$dir/$lg/t.b"
	cat "$here/gefs_tree.b" >> "$dir/$lg/t.b"
	sed "s/^Lgblk:.*/Lgblk:	con $lg;/" "$dir/$lg/dat.b" > "$dir/$lg/d" && mv "$dir/$lg/d" "$dir/$lg/dat.b"
	(cd "$dir/$lg" && "$LIMBO" -I"$ROOT/module" -gw -o t.dis t.b) || { echo "FAIL: gefs_tree: it does not build"; exit 1; }
	for s in ${GEFS_SEEDS:-4 7 21}; do
		truncate -s 256M "$dir/$lg/$s.img" 2>/dev/null || dd if=/dev/zero of="$dir/$lg/$s.img" bs=1048576 count=0 seek=256 2>/dev/null
		with_timeout 300 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "$n/$lg/t.dis $n/$lg/$s.img $s ${GEFS_OPS:-32000}; echo halt > /dev/sysctl" > "$dir/$lg/$s.out" 2>&1 < /dev/null &
	done
done
truncate -s 256M "$dir/names.img" 2>/dev/null || dd if=/dev/zero of="$dir/names.img" bs=1048576 count=0 seek=256 2>/dev/null
with_timeout 300 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "$n/14/t.dis $n/names.img names; echo halt > /dev/sysctl" > "$dir/names.out" 2>&1 < /dev/null
if grep -qx 'NAMES whole 1 lost 0' "$dir/names.out" && grep -q '^lost name: directory 1000, d in' "$dir/names.out"; then
	echo "PASS: gefs_tree: the check sees a lost name"
else
	echo "FAIL: gefs_tree: the check sees a lost name: $(tail -5 "$dir/names.out")"
	fail=1
fi
wait
for lg in 14 12; do
	for s in ${GEFS_SEEDS:-4 7 21}; do
		if grep -q FUZZOK "$dir/$lg/$s.out"; then
			echo "PASS: gefs_tree: blocks of 2^$lg: $(grep FUZZOK "$dir/$lg/$s.out")"
		else
			echo "FAIL: gefs_tree: blocks of 2^$lg, seed $s: $(tail -3 "$dir/$lg/$s.out")"
			fail=1
		fi
	done
done
exit $fail
