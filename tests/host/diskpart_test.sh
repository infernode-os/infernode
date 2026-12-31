#!/bin/bash
#
# tests/host/diskpart_test.sh
#
# disk/fdisk, disk/prep and disk/mbr (prep(8)) on disk images, as other
# systems partition them (partitions on megabyte boundaries, not the
# cylinders fdisk counts in).  Writing a table leaves the partitions that
# were not edited, and what is in them, where they are: fdisk moved each to
# a cylinder boundary and wrote its tables into the files of a logical
# partition; mbr with no -m wiped the table.  A table that refers to itself
# ends, one with no CHS numbers is read, a mistyped name or type is
# answered, a size the table cannot hold refused, and -w that wrote nothing
# fails.
#
# Skips (exit 77) when there is no emulator or no python3.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/diskpart.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}

cat > "$D/disk.py" <<'EOF'
import os, struct, sys
D = os.path.dirname(os.path.abspath(__file__)) + '/'
FAT, LINUX, EXT, NINE = 0xc, 0x83, 5, 0x39
CODE = b'\xaa' * 446
def ent(act, ty, off, size, chs=b'\xfe\xff\xff'):
    return bytes([act]) + chs + bytes([ty]) + chs + struct.pack('<II', off, size)
def image(name, secs, tables):
    with open(D + name, 'wb') as f:
        f.truncate(secs * 512)
        f.write(CODE)
        for lba, es in tables:
            f.seek(lba * 512 + 446)
            f.write(b''.join(es).ljust(64, b'\0') + b'\x55\xaa')
MB = 2048
TWO = [ent(0x80, FAT, 2048, 204800), ent(0, LINUX, 206848, 400000)]
ONE = [ent(0x80, FAT, 2048, 204800)]
DATA = ((208896, b'A'), (411648, b'B'))   # the two logicals' first sectors
NDATA = 200000
def make():
    for n in ('same', 'add', 'mbr', 'typo'):
        image(n, 1000 * MB, [(0, TWO)])
    for n in ('type', 'badtype', 'blank', 'ro'):
        image(n, 1000 * MB, [(0, ONE)])
    image('nochs', 100 * MB, [(0, [ent(0, FAT, 2048, 100000, b'\0\0\0')])])
    image('loop', 100 * MB, [(0, [ent(0, EXT, 0, 100000)])])
    image('loop2', 100 * MB, [(0, [ent(0, EXT, 2048, 100000)]),
        (2048, [ent(0, LINUX, 63, 1000), ent(0, EXT, 0, 5000)])])
    image('sec0', 1000 * MB, [(0, [])])
    image('big', 3 << 31, [(0, [])])
    image('big9', 3 << 31, [(0, [])])
    for n in ('names', 'over', 'small', 'full'):
        image(n, 100 * MB, [])
    image('log', 1000 * MB, [(0, [ONE[0], ent(0, EXT, 206848, 1000000)]),
        (206848, [ent(0, LINUX, 2048, NDATA), ent(0, EXT, 202752, 202048)]),
        (409600, [ent(0, LINUX, 2048, NDATA)])])
    with open(D + 'log', 'r+b') as f:
        for lba, c in DATA:
            f.seek(lba * 512); f.write(c * (NDATA * 512))
    os.mkdir(D + 'sd')
    image('sd/data', 1000 * MB, [(0, ONE)])
    with open(D + 'sd/ctl', 'w') as f:
        f.write('geometry 2048000 512\npart data 0 2048000\npart dos 2048 206848\n'
            'part a 300000 400000\npart b 400000 500000\n')
def parts(name):
    f = open(D + name, 'rb')
    def table(lba):
        f.seek(lba * 512 + 446); b = f.read(66)
        if b[64:] != b'\x55\xaa': return None
        return [(b[i+4],) + struct.unpack('<II', b[i+8:i+16]) for i in range(0, 64, 16) if b[i+4]]
    out = []
    for ty, off, size in table(0) or []:
        if ty not in (5, 15):
            out.append((ty, off, size)); continue
        lba = off
        for n in range(20):
            es = table(lba)
            if es is None:
                out.append('no table at %d' % lba); break
            out += [(t, lba + o, s) for t, o, s in es if t not in (5, 15)]
            nx = [off + o for t, o, s in es if t in (5, 15)]
            if not nx: break
            lba = nx[0]
    return out
rc = 0
def check(what, ok, got=''):
    global rc
    if ok: print('PASS:', what)
    else: print('FAIL: %s: %s' % (what, got)); rc = 1
def verify():
    st = {}
    out = open(D + 'out', errors='replace').read()
    for l in out.splitlines():
        w = l.split()
        if len(w) == 3 and w[0] == 'status': st[w[1]] = w[2]
    say = lambda n: open(D + n + '.o', errors='replace').read() if os.path.exists(D + n + '.o') else ''
    ok = lambda n: st.get(n) == 'ok'
    bad = lambda n: st.get(n) == 'failed'
    two = [(FAT, 2048, 204800), (LINUX, 206848, 400000)]
    one = two[:1]
    check('fdisk -w leaves partitions where they were', ok('same') and parts('same') == two, parts('same'))
    p = parts('add')
    check('fdisk -aw adds after the last partition, moving none',
        ok('add') and p[:2] == two and len(p) == 3 and p[2][0] == NINE and p[2][1] >= 606848 and sum(p[2][1:]) <= 1000 * MB, p)
    check('mbr writes its boot block and keeps the table',
        ok('mbr') and parts('mbr') == two and open(D + 'mbr', 'rb').read(2) == b'\xeb\x3c', parts('mbr'))
    f = open(D + 'log', 'rb'); whole = True
    for lba, c in DATA:
        f.seek(lba * 512); whole = whole and f.read(NDATA * 512) == c * (NDATA * 512)
    want = one + [(LINUX, a, NDATA) for a, c in DATA]
    check('fdisk -w leaves logical partitions where they were', ok('log') and parts('log') == want, parts('log'))
    check('and every byte in them', whole, 'overwritten')
    p = parts('sec0')
    check('logical partitions from cylinder 0, with a gap between, are there after',
        len(p) == 2 and all(type(x) is tuple for x in p) and p[0][1] < 50 * MB <= 60 * MB < p[1][1] <= 60 * MB + 512, p)
    check('a table with no CHS numbers is read', ok('nochs') and 'part dos 2048 102048' in say('nochs'), say('nochs')[-200:])
    for n in ('loop', 'loop2'):
        check('an extended table that refers to itself is refused (%s)' % n, bad(n) and 'refers to itself' in say(n), say(n)[-200:])
    check('t of no such partition is answered, what was written stays',
        '?unknown partition' in say('typo') and parts('typo') == [(LINUX,) + two[0][1:], two[1]], parts('typo'))
    check('a type typed at the prompt is set', parts('type') == [(LINUX,) + one[0][1:]], parts('type'))
    check('a type that is none is refused', '?unknown partition type' in say('badtype'), say('badtype')[-200:])
    check('a blank line at the prompt is not the end', 'exception' not in say('blank') and say('blank').count('p1') == 2, say('blank')[-200:])
    check('-w on a disk not to be written fails', bad('ro') and bad('ropr'), (st.get('ro'), st.get('ropr')))
    check('-s that is no size is refused', bad('ssize') and bad('ssizepr'), (st.get('ssize'), st.get('ssizepr')))
    check('fdisk refuses a partition too big for the table', bad('big') and parts('big') == [], parts('big'))
    check('mbr -9 refuses one too', bad('big9') and parts('big9') == [], parts('big9'))
    check('R puts the table and the kernel\'s partitions back, once',
        parts('sd/data') == one and say('sd').count('restored') == 1
        and open(D + 'sd/ctl').read().count('part b 400000 500000') == 2, say('sd')[-200:])
    t = open(D + 'names', 'rb').read(1024)[512:]
    check('prep takes a name past Latin-1', t.startswith('part → 100 200\npart ok 300 400\n'.encode()), t[:40])
    t = open(D + 'over', 'rb').read(1024)[512:]
    check('prep keeps the edit when its table is too long for the sector',
        '?partition table bigger' in say('over') and t.startswith(b'part name13 130 135\n') and b'name32' in t, say('over')[-200:])
    check('prep -aw with no room fails, and writes nothing', bad('small') and not any(open(D + 'small', 'rb').read(1024)[512:]), st.get('small'))
    check('every command ended', 'END' in out, out[-300:])
    if os.path.exists(D + 'outfull'):
        o = open(D + 'outfull', errors='replace').read()
        check('a failed write has prep try to put the old table back', 'attempting to restore' in o and 'error seeking' not in o, o[-300:])
if sys.argv[1] == 'make': make()
else:
    verify(); sys.exit(rc)
EOF
python3 "$D/disk.py" make || exit 1

cat > "$D/run.sh" <<EOF
load std expr
cd $T
fn st { n=\${hd \$*}; c=\${tl \$*}; if {\$c >\$n.o >[2=1]} {echo status \$n ok} {echo status \$n failed} }
st same disk/fdisk -w same
st add disk/fdisk -aw add
st mbr disk/mbr mbr
st log disk/fdisk -w log
{echo 'a s1 0 50'; echo 'a s2 60 \$'; echo w} | st sec0 disk/fdisk sec0
st nochs disk/fdisk -p nochs
{echo t p1 LINUX; echo w; echo t p9 LINUX; echo p} | st typo disk/fdisk typo
{echo t p1; echo linux; echo w} | st type disk/fdisk type
echo t p1 nonsense | st badtype disk/fdisk badtype
{echo t p1; echo; echo p} | st blank disk/fdisk blank
st ro disk/fdisk -raw ro
st ropr disk/prep -rbw -a nvram ro
st ssize disk/fdisk -s -512 -p same
st ssizepr disk/prep -s -512 -p same
st big disk/fdisk -baw big
st big9 disk/mbr -9 big9
{echo w; echo R} | st sd disk/fdisk sd/data
{echo 'a → 100 200'; echo a ok 300 400; echo w} | st names disk/prep names
{
	for i in \`{seq 1 32} {echo a name\$i \${expr \$i 10 '*'} \${expr \$i 10 '*' 5 +}}
	echo w
	for i in \`{seq 1 12} {echo d name\$i}
	echo w
} | st over disk/prep over
st small disk/prep -bw -a fs small
echo END
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
# apart, as before the fix these went on until they had all of memory
for l in loop loop2; do
	cat > "$D/run.sh" <<EOF
load std
if {disk/fdisk -p $T/$l} {} {echo; echo status $l failed}
echo halt > '#c/sysctl'
EOF
	SDL_VIDEODRIVER=dummy with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null 2>&1 | head -c 4000 > "$D/$l.o"
	grep '^status' "$D/$l.o" >> "$D/out"
done
# a write the host refuses: no file may be written at all
cat > "$D/run.sh" <<EOF
disk/prep -bw -a nvram $T/full
echo halt > '#c/sysctl'
EOF
( trap '' XFSZ; ulimit -f 0; SDL_VIDEODRIVER=dummy with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null 2>&1 ) | cat > "$D/outfull"
python3 "$D/disk.py" verify
rc=$?
[ $rc = 0 ] && echo "PASS: diskpart_test"
exit $rc
