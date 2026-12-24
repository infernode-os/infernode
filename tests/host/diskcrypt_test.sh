#!/bin/bash
#
# tests/host/diskcrypt_test.sh
#
# disk/crypt (diskcrypt(4), diskcrypt(2)): an encrypted volume served as
# a file, through tests/diskcrypt/drive.sh under -c1 and -c0:
#
#   - made once, and not over a device that holds something; two
#     recovery keys, either opening it and a wrong one not; the data
#     file the volume's size and its owner's alone;
#   - a megabyte written and read back, and bytes in the middle of a
#     unit; the device holding none of it in clear; no server left
#     after the unmount; -R refusing a write;
#   - Python (tests/host/diskcrypt/model.py: OpenSSL's XTS, HKDF, HMAC
#     and AES-GCM, from the manual's description) reading the same bytes
#     from the device with the recovery key, the header's check as the
#     description has it; and a volume Python made opened, read and
#     written by disk/crypt, the write read back by Python;
#   - keep and forget: opened with nobody there only while kept, and
#     kept only by whoever can open it;
#   - slots: a device (tests/fakekey.b) added and opening it, a third
#     recovery key added by the device, a slot taken away and its key
#     then opening nothing, never fewer than two, none changed without
#     a key;
#   - the first copy of the header written over: said, opened by the
#     other, made again;
#   - gefs reamed on a volume, files, a snapshot, halted, the volume
#     opened again by its other key: gefs's check clean and the files
#     there; none of their names or contents on the device.
#
# tests/diskcrypt_test.b is the library's own test; tests/host/
# armcrypto_test.sh the cipher's.
#
# Run from project root: ./tests/host/diskcrypt_test.sh [0|1]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
python3 -c 'import cryptography' 2>/dev/null || { echo "SKIP: no Python cryptography package"; exit 77; }
PY="python3 -I $ROOT/tests/host/diskcrypt/model.py"

one() {
	c=$1
	D=$ROOT/tmp/diskcrypt$c
	rm -rf "$D"
	mkdir -p "$D"
	truncate -s 8M "$D/img"
	truncate -s 8M "$D/used"; echo a file system of somebody | dd of="$D/used" conv=notrunc 2>/dev/null
	truncate -s 200M "$D/gimg"
	{ echo "a sentence nobody else should read"; head -c 1000000 /dev/urandom; } > "$D/plain"
	$PY make "$D/pyimg" 6000000 > "$D/pyrec"
	with_timeout 100 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "sh /tests/diskcrypt/drive.sh /tmp/diskcrypt$c; echo halt > /dev/sysctl" > "$D/log" 2>&1 < /dev/null
	r=0
	want() {
		if grep -q -- "$2" "$D/log"; then echo "PASS: -c$c: $1"
		else echo "FAIL: -c$c: $1 (wanted: $2)"; r=1; fi
	}
	ok() { if eval "$2"; then echo "PASS: -c$c: $1"; else echo "FAIL: -c$c: $1"; r=1; fi; }
	want "a device with no volume" '^nothing refused .*not an encrypted volume'
	want "a device that holds something is not made a volume" '^used refused .*not empty'
	ok "and is as it was" 'head -c 27 "$D/used" | grep -q "a file system of somebody"'
	want "two recovery keys" '^keys 2$'
	want "a volume is not made over a volume" '^twice refused .*already'
	want "nor when forced" '^twiceforced refused .*already'
	want "ls: its size" '^ls size 7274496$'
	want "ls: its slots" '^ls slot recovery2 recovery made 20'
	want "a wrong recovery key" '^badkey refused .*not a recovery key'
	want "no key at all" '^nokey refused .*no slot for a device'
	want "opened by a recovery key" '^opened $'
	want "data is the volume's size and its owner's alone" '^file --rw------- M [0-9]* [a-z]* [a-z]* 7274496 .*/data$'
	want "status" '^status slots 2$'
	want "a megabyte written and read back" '^whole same$'
	want "bytes in the middle of a unit" '^mid in the middle of a unit$'
	want "unmounted" '^unmounted $'
	want "and no server left" '^servers 0$'
	want "the other key, to read" '^again in the middle of a unit$'
	want "a volume open to read refuses a write" '^rowrite refused'
	want "and says so" '^status mode ro$'
	want "keep needs a key" '^keepnokey refused'
	want "kept" '^ls kept yes$'
	want "kept, it opens with nobody there" '^keptopen ok'
	want "forgotten, it does not" '^forgotten refused .*no slot for a device'
	want "a slot is not added without a key" '^addnokey refused'
	want "a slot for a device" '^addslot $'
	want "one name, one slot" '^sameslot refused .*a slot yubi already'
	want "the device opens it" '^bydevice in the middle of a unit$'
	want "the device adds a third recovery key" '^third 1$'
	want "which opens it" '^thirdopens ok'
	want "a slot taken away" '^removed refused .*no slot recovery2'
	want "and its key opens nothing" '^oldkey refused .*opens none of the slots'
	want "never fewer than two" '^toofew refused .*keeps 2 slots'
	want "two slots left" '^slots 2$'
	want "a password of 5 characters is refused" '^pwshort refused .*at least 8 characters'
	want "a password slot added by a recovery key" '^pwslot $'
	want "listed as one" '^ls slot word password made '
	want "the password opens the volume" '^pwopen ok'
	want "with its data" '^bypassword in the middle of a unit$'
	want "another does not" '^pwwrong refused .*that password opens none'
	want "nor the password given as a recovery key" '^pwasrec refused'
	want "a recovery key and a password at once refused" '^pwboth refused'
	want "a second password slot, added by the first password, opens it" '^pw2open ok'
	want "and not the slot named" '^pw2wrongslot refused .*that password opens none'
	want "taken away, a password opens nothing" '^pwgone refused .*no slot for a password'
	want "two slots again" '^slotsafter 2$'
	want "a lost copy of the header is said" '^onecopy .*one copy of its header cannot be read'
	want "and the volume opens" '^onecopy-open ok'
	want "with its data" '^afterloss in the middle of a unit$'
	want "and the copy is made again" '^repaired 0$'
	want "a volume Python made opens" '^pyopen ok'
	want "and reads as Python wrote it" '^py unit 3 of a volume Python made'
	want "gefs reamed on a volume" '^ream $'
	want "gefs check" '^check0 $'
	want "gefs check after a restart, by the other key" '^check1 $'
	want "its file" '^gefs a file in gefs on an encrypted volume$'
	want "its megabyte" '^gefs big same$'
	want "its directory and snapshot" '^gefs files 199 snap 200$'
	want "gefs opening the volume itself: its check" '^direct check $'
	want "the file made through the server" '^direct a file in gefs on an encrypted volume$'
	want "the megabyte" '^direct big same$'
	want "-K with the file system served on the standard input refused" '^direct stdin gefs: -K and -P read the standard input'
	want "a wrong recovery key refused" '^direct badkey gefs: .*recovery key'
	want "no key asked for and none kept: refused" '^direct nokey gefs: .*no slot for a device'
	want "-K on what is no volume refused" '^direct notvol gefs: .*not an encrypted volume'
	want "opened by the kept key, with nobody there" '^direct kept $'
	want "what it wrote read back" '^direct written with no server between$'
	want "the same file system through the server afterwards" '^layered after direct $'
	want "ran to its end" '^done$'

	# Python, from the description: the same bytes, by either key left
	ok "Python reads the device by the description" '[ "$($PY read "$D/img" "$D/r1" 0 34)" = "a sentence nobody else should read" ]'
	ok "and the middle of a unit" '[ "$($PY read "$D/img" "$D/r1" 70001 23)" = "in the middle of a unit" ]'
	ok "and all of the megabyte but those bytes" '$PY read "$D/img" "$D/r1" 100000 900000 | cmp -s - <(tail -c +100001 "$D/plain" | head -c 900000)'
	ok "its slots are those left" '[ "$($PY slots "$D/img")" = "recovery1 yubi" ]'
	ok "Python reads what InferNode wrote into its volume" '$PY read "$D/pyimg" "$D/pyrec" 20480 40 | grep -q "written by InferNode into a volume of Py"'
	# nothing in clear on the devices
	ok "none of it in clear on the device" '! grep -q -a "nobody else should read\|in the middle of a unit" "$D/img"'
	ok "nor the names and contents gefs was given" '! grep -q -a "unlikelyname\|a file in gefs\|nobody else should read\|no server between" "$D/gimg"'
	ok "nor any key in the logs" '! grep -q -f <(tr -d - < "$D/rec" | cut -c1-24) "$D/log" "$D/init.err"'
	[ $r = 0 ] || { echo "--- $D/log"; cat "$D/log" | cut -c1-300; }
	[ $r = 0 ] && rm -rf "$D"
	return $r
}

rc=0
for c in ${1:-1 0}; do
	one $c || rc=1
done
exit $rc
