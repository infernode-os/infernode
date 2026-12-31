#!/bin/sh
#
# iostats_test.sh — iostats(4)'s report against what the command did.
#
# A read held for a second is reported as one of a second (it was one of
# a millisecond: /dev/time's microseconds were taken for nanoseconds, so
# every time was a thousandth of itself and every rate a thousand times);
# what is written to a file the command made is that file's (it was its
# directory's); a request refused has a time (the fastest printed was
# 1099511 ms).  Bytes read and written are the command's, by many
# programs at once too.
#
# Runs on any emulator build, headless included.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in iostats cat cp sh sh/file2chan; do
	[ -f "dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

D=$(mktemp -d "$ROOT/.iostats.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/${D##*/}
mkdir "$D/s"
head -c 3000000 /dev/zero > "$D/in"

cat > "$D/run.sh" <<X
load std file2chan
file2chan $T/s/slow {if {~ \${rget offset} 0} {sleep 1; rread hello} {rread ''}} {} {}
iostats cat $T/s/slow >[2] $T/slow.out
iostats cp $T/in $T/made >[2] $T/cp.out
iostats sh -c 'echo x > /prog/none' >[2] $T/refused.out
iostats sh -c 'load std; for i in 1 2 3 4 5 6 7 8 {cp $T/in $T/m\$i &}; for i in 1 2 3 4 5 6 7 8 9 10 {sleep 1; if {cmp $T/in $T/m1; cmp $T/in $T/m8} {raise ok}}' >[2] $T/many.out
echo halt > '#c/sysctl'
X
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g64x64 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/log" 2>&1 || true

rc=0
check()
{
	if eval "$2"; then echo "PASS: $1"; else echo "FAIL: $1"; cat "$D/$3"; rc=1; fi
}
msg() { awk -v m="$2" -v c="$3" '$1 == m && NF == 10 {print $c}' "$D/$1" | head -1; }
file() { awk -v f="$T/$2" -v c="$3" '$6 == f && NF == 6 {print $c}' "$D/$1" | head -1; }
num() { case "$1" in ''|*[!0-9]*) return 1;; esac; }

h=$(msg slow.out read 4)
check "a read of a second takes a second" 'num "$h" && [ $h -ge 900 ] && [ $h -lt 20000 ]' slow.out
check "bytes read are the file's" '[ "$(file cp.out in 3)" = 3000000 ]' cp.out
check "bytes written are the new file's" '[ "$(file cp.out made 5)" = 3000000 ]' cp.out
w=$(msg refused.out create 3)
check "a refused request has a time" 'num "$w" && [ $w -lt 20000 ] && ! grep -q 1099511 "$D/refused.out"' refused.out
n=0; for i in 1 2 3 4 5 6 7 8; do [ "$(file many.out m$i 5)" = 3000000 ] && n=$((n+1)); done
check "eight copies at once each counted" '[ $n -eq 8 ]' many.out
exit $rc
