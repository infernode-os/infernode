#!/bin/sh
#
# gefs_flush_test.sh -- disk/gefs flushes the device for commits, and not
# otherwise. A flush is most of what a small commit costs on a disk that
# turns. Each commit of a small change has 6; it had 14, as every arena's
# log was compressed every time, and a big write had one more each time
# an arena's log block filled.
#
# Counted in the -W journal, which has an F for each flush.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "gefs_flush_test: SKIP (no emu)"; exit 77; }
[ -f "$ROOT/dis/disk/gefs.dis" ] || { echo "gefs_flush_test: SKIP (no dis/disk/gefs.dis)"; exit 77; }
command -v python3 >/dev/null || { echo "gefs_flush_test: SKIP (no python3)"; exit 77; }

dir=$(mktemp -d "$ROOT/.gefsflush.XXXXXX")
trap 'rm -rf "$dir"' EXIT
n=/${dir##*/}
truncate -s 512M "$dir/g.img" 2>/dev/null || dd if=/dev/zero of="$dir/g.img" bs=1048576 count=0 seek=512 2>/dev/null
head -c 100000000 /dev/urandom > "$dir/big"
mkdir "$dir/m" "$dir/a"

out=$(with_timeout 300 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "
load std
disk/gefs -r \`{cat /dev/user} $n/g.img
disk/gefs -W $n/j -M main:$n/m -M adm:$n/a $n/g.img
echo sync > $n/a/ctl
cp $n/j $n/j0
for(i in \`{seq 1 20}) { echo \$i > $n/m/f\$i; echo sync > $n/a/ctl }
cp $n/j $n/j1
cp $n/big $n/m/big
echo sync > $n/a/ctl
cp $n/j $n/j2
cmp $n/big $n/m/big && echo BIG^SAME
echo halt > $n/a/ctl
disk/gefs -c $n/g.img
echo CHECK \$status
echo halt > /dev/sysctl" 2>&1)

python3 -I - "$dir" <<'PY'
import sys
def count(p):
    j = open(p, 'rb').read()
    i = f = sb = 0
    while i < len(j):
        if j[i:i+1] == b'F':
            f += 1
            i += 1
        else:
            sb += j[i+1:i+9] == bytes(8)	# superblock 0: once a commit
            i += 9 + 16384
    return f, sb
c = [count(sys.argv[1] + '/j%d' % k) for k in range(3)]
bad = 0
for what, a, b in ('small commits', c[0], c[1]), ('a big write', c[1], c[2]):
    f, n = b[0]-a[0], b[1]-a[1]
    ok = n > 0 and f <= 6*n + 2	# 2: a log compressed now and then
    bad |= not ok
    print('%s: gefs_flush: %s: %d flushes in %d commits' % ('PASS' if ok else 'FAIL', what, f, n))
sys.exit(bad)
PY
fail=$?
for w in BIGSAME 'CHECK '; do
    printf '%s\n' "$out" | grep -qx "$w" || { echo "FAIL: gefs_flush: no '$w'"; printf '%s\n' "$out" | tail; fail=1; }
done
exit $fail
