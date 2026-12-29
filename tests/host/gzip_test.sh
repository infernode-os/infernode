#!/bin/bash
#
# tests/host/gzip_test.sh
#
# gzip(1) and gunzip(1) do not lose the file they replace:
#   - on a full disk (a memfs of 30000 bytes) the file is kept, and gzip
#     fails.  One under 8K is written as it is closed, which was not
#     looked at: the file was removed, its copy empty, and gzip succeeded
#   - a/x and b/x are a/x.gz and b/x.gz, beside what they replace as the
#     manual page has it: both were x.gz in the current directory, and the
#     first was lost; gunzip puts them back, byte for byte
#   - a directory is refused: an empty one was removed
#   - a file that is not there, among others, is a failing status, and the
#     others are compressed
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in gzip gunzip memfs dd; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: $f not built"; exit 77; }
done
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/gzip.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
mkdir "$D/full" "$D/a" "$D/b" "$D/empty"
head -c 20000 /dev/urandom > "$D/a/x"; echo second > "$D/b/x"
cp "$D/a/x" "$D/a.kept"; cp "$D/b/x" "$D/b.kept"
cat > "$D/run.sh" <<EOF
load std
fn st { if {\$*} {echo \$1 ok} {echo \$1 failed} }
memfs -m 30000 $T/full
cd $T/full
dd -if /dev/notquiterandom -of data -bs 1000 -count 7 >[2] /dev/null
dd -if /dev/notquiterandom -of fill -bs 1000 -count 21 >[2] /dev/null
cp data $T/data.kept
echo '<<< full >>>'; st gzip data; ls
cp data $T/data.after
cd $T
echo '<<< names >>>'; st gzip a/x b/x; ls a b x.gz >[2] /dev/null
echo '<<< back >>>'; st gunzip a/x.gz b/x.gz; ls a b >[2] /dev/null
echo '<<< dir >>>'; st gzip empty; ls -d empty
echo one > one
echo '<<< missing >>>'; st gzip nosuch one; gunzip < one.gz
echo '<<< end >>>'
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
rc=0
part() { awk -v n="<<< $1 >>>" '$0 == n { on = 1; next } /^<<< / { on = 0 } on' "$D/out"; }
ok() {	# what command...
	w=$1; shift
	if "$@"; then echo "PASS: $w"; else echo "FAIL: $w"; rc=1; bad=1; fi
}
said() { part "$1" | grep -q -- "$2"; }
same() { [ -s "$1" ] && cmp -s "$1" "$2"; }
ok "a full disk: gzip fails" said full '^gzip failed$'
ok "and the file is still there, whole" same "$D/data.after" "$D/data.kept"
ok "each file is compressed beside itself" [ "$(part names | tr '\n' ' ')" = "gzip ok a/x.gz b/x.gz " ]
ok "gunzip puts them back" said back '^gunzip ok$'
ok "the first byte for byte" same "$D/a/x" "$D/a.kept"
ok "and the second" same "$D/b/x" "$D/b.kept"
ok "a directory is refused" said dir '^gzip failed$'
ok "and is still there" [ -d "$D/empty" ]
ok "a file that is not there: gzip fails" said missing '^gzip failed$'
ok "and does the others" said missing '^one$'
grep -q '^<<< end >>>$' "$D/out" || { echo "FAIL: the script did not finish"; bad=1; rc=1; }
[ -z "${bad:-}" ] || cat "$D/out"
exit $rc
