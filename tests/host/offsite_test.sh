#!/bin/sh
#
# tests/host/offsite_test.sh
#
# Sealed snapshots copied where their keeper cannot read them, and
# read back on another machine: ventiblocks(8), offsite(8) and snapd's
# -k, under -c1 and -c0 (tests/venti/offsite.sh is the Inferno side).
#
#  - ventiblocks lists every block of a store's data file, whole and
#    compressed, as a reader of the format written apart from it does
#    (Python, from ventisrv(8)'s description); a file cut inside a
#    block is "short" and one with something else in it "bad", the
#    blocks before listed;
#  - offsite copies the store as files of whole blocks that put end to
#    end are the data file, and the ring as one file that is replaced;
#    says which are behind; writes nothing when nothing is new; leaves
#    a good copy alone when its directory is full or away; refuses a
#    directory that holds another store's copy;
#  - a home with no lib directory is given one (a new one has none);
#  - a store with blocks that are not sealed is not copied unless asked;
#  - snapd seals under the class named, fails rather than store
#    anything in clear when the class cannot be used, and says "not
#    encrypted" when none is named;
#  - a second machine with the store's copy, the ring's copy and a
#    recovery key reads the archive back byte for byte, and without
#    the recovery key does not;
#  - nothing of the files is in the store's copy.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
for f in ventiblocks ventisrv ventikeys vacput vacget snapd; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

cat > "$ROOT/tmp/offsite_model.py" <<'PY'
# the blocks of a ventisrv data file, as ventiblocks(8) lists them
import hashlib, struct, sys, zlib
d = open(sys.argv[1], 'rb').read()
SEAL = b'vseal1\xf5\n'
o = 0
def line(off, nxt, typ, b, score, t):
	assert hashlib.sha384(b).digest() == score
	key = '-'
	if len(b) > 72 and b[:8] == SEAL:
		key = b[8:24].hex()
	print(off, nxt, typ, len(b), score.hex(), t, key)
while o < len(d):
	magic = struct.unpack('>I', d[o:o+4])[0]
	if magic == 0x2f9d8384:
		score = d[o+4:o+52]
		typ, size, t = struct.unpack('>BHI', d[o+52:o+59])
		line(o, o+59+size, typ, d[o+59:o+59+size], score, t)
		o += 59+size
	elif magic == 0x78c66384:
		nb, dsize = struct.unpack('>BH', d[o+4:o+7])
		h = d[o+7:o+7+nb*55]
		raw = zlib.decompress(d[o+7+nb*55:o+7+nb*55+dsize], -15)
		nxt = o+7+nb*55+dsize
		at = 0
		for i in range(nb):
			e = h[i*55:(i+1)*55]
			typ, size, t = struct.unpack('>BHI', e[48:55])
			line(o, nxt, typ, raw[at:at+size], e[:48], t)
			at += size
		o = nxt
	else:
		sys.exit('bad magic at %d' % o)
PY

one() {
	c=$1
	D=$ROOT/tmp/offsite$c
	rm -rf "$D"
	mkdir -p "$D/src/sub" "$D/store" "$D/z" "$D/text" "$D/vault" "$D/usb" "$D/away" "$D/other" "$D/plainok" "$D/pieces" "$D/home" "$D/home7" "$D/usr/inferno/snapshots"
	echo "a sentence nobody else should read" > "$D/src/secret"
	head -c 300000 /dev/urandom > "$D/src/big"
	echo x > "$D/src/sub/unlikelyfilename"
	i=0; while [ $i -lt 4000 ]; do echo "the same line of text, over and over, $((i % 7))"; i=$((i+1)); done > "$D/text/t"
	head -c 600 /dev/urandom > "$D/other/data.0000000000000000"
	: > "$D/store/data"; : > "$D/store/index"; : > "$D/z/data"; : > "$D/z/index"
	with_timeout 240 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "sh /tests/venti/offsite.sh /tmp/offsite$c 1741$c a; echo halt > /dev/sysctl" > "$D/log" 2>&1 < /dev/null
	r=0
	want() {
		if grep -q -- "$2" "$D/log"; then echo "PASS: -c$c: $1"
		else echo "FAIL: -c$c: $1 (wanted: $2)"; r=1; fi
	}
	ok() { if eval "$2"; then echo "PASS: -c$c: $1"; else echo "FAIL: -c$c: $1"; r=1; fi; }

	want "a store is listed to its end" '^list1 $'
	want "every block of a sealed archive has a key" '^blocks1 [1-9][0-9]* plain 0$'
	ok "the archive's root is listed with its score" '[ "$(grep "^root1 " "$D/log" | cut -d" " -f2)" = "$(grep "^s1 " "$D/log" | cut -d" " -f2)" ]'
	ok "the last block ends where the file does" 'grep "^end1 " "$D/log" | awk "{exit !(\$2 == \$4 && \$2 > 0)}"'
	ok "as Python reads the same file" 'python3 -I "$ROOT/tmp/offsite_model.py" "$D/store/data" > "$D/model" && head -n "$(wc -l < "$D/list1")" "$D/model" | cmp -s - "$D/list1"'
	want "the standard input" '^stdin same$'
	want "from an offset" '^offset same$'
	want "an offset inside a block" '^midblock refused .*no block begins here'
	want "a file cut inside a block: short, the blocks before listed" '^torn short [1-9] .*ends inside a block'
	want "something that is no block: bad, the blocks before listed" '^junk bad 4 .*no block begins here'
	want "no file" '^nofile refused '
	want "an offset that is no number" '^badoffset refused .*usage'
	want "a store that compresses" '^listz  *[1-9]'
	ok "its blocks as Python inflates them" 'python3 -I "$ROOT/tmp/offsite_model.py" "$D/z/data" | cmp -s - "$D/listz"'
	ok "some of them compressed together" '[ "$(awk "{print \$1}" "$D/listz" | sort | uniq -d | wc -l)" -gt 0 ]'

	want "a directory by its full name" '^add-relative refused .*full name'
	want "that is there" '^add-nodir refused .*not a directory'
	want "and not the store" '^add-itself refused .*the store itself'
	want "nor where the ring is" '^add-ringitself refused .*where the ring is'
	want "a kind that is none" '^add-kind refused .*usage'
	want "no ring in clear" '^add-plainring refused .*usage'
	want "a copy not listed is not made" '^sync-unlisted refused .*not listed'
	want "nor unlisted" '^rm-unlisted refused .*not listed'
	want "nor listed twice" '^add-twice refused .*listed already'
	want "three listed, none copied yet" '^listed 3 never 3$'
	want "the first copies made" '^sync1  *3$'
	want "all current" '^current1 3$'
	want "the store's copy is one file" "^vault1 /tmp/offsite$c/vault/data.0000000000000000\$"
	want "nothing new, nothing written" '^sync1b  *0 1$'
	want "more archived: the stores' copies behind, the ring's not" '^behind2 2 ring 1$'
	want "one copy brought up to date alone" '^one 2 1$'
	ok "the pieces end to end are the store's data file" '[ "$(grep "^vault2 " "$D/log" | awk "{print (\$2 == 2 && \$3 == \$4)}")" = 1 ]'
	ok "a copy cut into files of a few blocks is the same store, and current" 'grep "^pieces " "$D/log" | awk "{exit !(\$2 > 5 && \$3 == \$4 && \$5 == \"current\")}"'
	want "a change of the ring: its copy is behind" '^ring3 1$'
	want "and replaced" '^ring3 copied$'
	want "with no other file left" '^ring3 left 1$'
	want "a full directory: the ring is not copied" '^ringfull refused .*not copied'
	want "the copy before is kept" '^ringfull kept$'
	want "and nothing half made" '^ringfull left 0$'
	want "it is behind" '^ringfull 1$'
	want "a full directory: the store is not copied" '^storefull refused .*not copied'
	want "and nothing left there" '^storefull left 0$'
	want "a directory that is away is said" '^away refused .*not there'
	want "and the others are still current" '^away others 3$'
	want "a directory with another store's copy" '^other refused .*another store'

	want "snapd with no class: not encrypted, and says so" '^snap-plain status ok .*; not encrypted$'
	want "a class the ring has not: the snapshot fails" '^snap-noclass failed$'
	want "and nothing is stored in its place" '^snap-noclass added 0$'
	want "the class file's class" '^snap-sealed status ok .* vac:[0-9a-f]\{96\}$'
	want "sealed: no block in clear" '^snap-sealed plain 0$'
	want "the log names the class" '^snap-sealed log .* vac:[0-9a-f]\{96\} daily$'
	want "snapd -k" '^snap-k log .* vac:[0-9a-f]\{96\} legal$'
	want "a store with blocks in clear is not copied" '^plainstore refused .*not sealed'
	want "the copy as it was" '^plainstore files 2$'
	want "unless asked" '^plainok ok'
	ok "whole" '[ "$(grep "^plainok " "$D/log" | tail -1 | awk "{print (\$2 == \$3)}")" = 1 ]'

	ok "the security check: snapshots in clear" 'grep -q "^WARN SNAPSHOTS .*in clear" "$D/sec1"'
	ok "sealed, and the ring's copy current" 'grep -q "^PASS SNAPSHOTS .*daily" "$D/sec2" && grep -q "^PASS SNAPSHOTS-KEYS" "$D/sec2"'
	ok "no copy of the ring" 'grep -q "^WARN SNAPSHOTS-KEYS .*no copy" "$D/sec3"'
	want "the first machine finished" '^done$'

	# from outside
	ok "the copy's files are the data file's first bytes" 'cat "$D"/vault/data.* | cmp -s - "$D/store/data" || [ "$(cat "$D"/vault/data.* | wc -c)" -le "$(wc -c < "$D/store/data")" ] && cat "$D"/vault/data.* | cmp -s -n "$(cat "$D"/vault/data.* | wc -c)" - "$D/store/data"'
	ok "nothing of the files in a copy" '! cat "$D"/vault/data.* "$D"/usb/data.* | grep -q -a -e "nobody else should read" -e unlikelyfilename'
	ok "the ring's copy is its owner's alone" '[ "$(stat -c %a "$D/usb/ventikeys")" = 600 ]'

	# another machine: the copies and a recovery key
	with_timeout 100 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "sh /tests/venti/offsite.sh /tmp/offsite$c 1743$c b; echo halt > /dev/sysctl" > "$D/logb" 2>&1 < /dev/null
	wantb() {
		if grep -q -- "$2" "$D/logb"; then echo "PASS: -c$c: $1"
		else echo "FAIL: -c$c: $1 (wanted: $2)"; r=1; fi
	}
	ok "another machine finds the last archive in the copy" '[ "$(grep "^b-score " "$D/logb" | cut -d" " -f2)" = "$(grep "^s2 " "$D/log" | cut -d" " -f2)" ]'
	wantb "which the copies alone do not open" '^b-locked refused '
	wantb "and a recovery key does" '^b-get ok'
	ok "the files are the same" 'diff -r "$D/src" "$D/b/get/src" >/dev/null'
	ok "no recovery key in a log" '! grep -q -F -f "$D/recovery" "$D/log" "$D/logb"'
	[ $r = 0 ] || { echo "--- log"; cat "$D/log"; echo "--- logb"; cat "$D/logb"; }
	return $r
}

rc=0
for c in ${1:-1 0}; do one $c || rc=1; done
rm -f "$ROOT/tmp/offsite_model.py"
exit $rc
