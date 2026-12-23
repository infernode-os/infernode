#!/bin/sh
# rm_symlink_test.sh -- `rm -r` of a host directory with symbolic links in
# it removes the links, and nothing they lead to.
#
# A link to a directory is a directory to Inferno, which has no links.  The
# host refused to remove it as one, so rm -r went on into it and removed
# the files there, outside the tree it was given.
#
# Exit 0 on success, 1 on failure, 77 if emu is not built (skip).

. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "rm_symlink_test: SKIP (no emu)"; exit 77; }

dir=$(mktemp -d "$ROOT/.rm_symlink.XXXXXX")
trap 'rm -rf "$dir"' EXIT
name=${dir##*/}

mkdir -p "$dir/keep/sub" "$dir/d/sub/empty" "$dir/e"
echo keep > "$dir/keep/f"
echo keep > "$dir/keep/sub/f"
echo go > "$dir/d/sub/f"
ln -s "$dir/keep" "$dir/d/dir"
ln -s ../../keep "$dir/d/sub/dir"
ln -s ../keep/f "$dir/d/file"
ln -s nowhere "$dir/d/dangling"
ln -s keep "$dir/top"
# fs mergewrite takes away what is only in the tree it writes over
mkdir -p "$dir/src" "$dir/dst/y"
echo new > "$dir/src/x"
ln -s ../../keep "$dir/dst/y/dir"
ln -s ../keep "$dir/dst/z"
# an agent's staged files, discarded
mkdir -p "$dir/cow/a/b"
echo staged > "$dir/cow/a/b/f"
ln -s ../../keep "$dir/cow/a/dir"
ln -s ../keep "$dir/cow/dir"
ln -s nowhere "$dir/cow/a/dangling"

with_timeout 30 "$EMU" -c0 -r"$ROOT" /dis/sh.dis -c "
rm -r /$name/d
rm /$name/top
rm -r /$name/e
cd /$name
fs mergewrite {compose A} dst {walk src}
/tests/cowrevert.dis /$name/cow
echo halt > /dev/sysctl" >"$dir/log" 2>&1

fail=0
check() {
    if [ "$1" = 0 ]; then
        echo "PASS: $2"
    else
        echo "FAIL: $2"
        fail=1
    fi
}

[ "$(cat "$dir/keep/f" "$dir/keep/sub/f" 2>/dev/null)" = "keep
keep" ]; check $? "what the links lead to is all there"
[ ! -e "$dir/d" ]; check $? "the tree with the links in it is gone"
[ ! -L "$dir/top" ]; check $? "a link to a directory is removed"
[ ! -e "$dir/e" ]; check $? "an empty directory is removed"
[ "$(ls "$dir/dst")" = x ]; check $? "fs mergewrite removes a tree with links in it"
[ -z "$(ls "$dir/cow")" ]; check $? "what is staged in a cowfs overlay is discarded, links in it too"
[ $fail = 0 ] || cat "$dir/log"
exit $fail
