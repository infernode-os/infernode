#!/bin/sh
#
# tests/host/venti_seal_test.sh
#
# Venti archives sealed, kept and expired (ventikeys(8), vacput -k,
# vacget -k, vacfs -k), with a factotum and a ventisrv, under -c1 and
# -c0: tests/venti/seal.sh does the work with a clock of its own.
# From outside: nothing of the files is in the store, nor any of a key
# in the ring's file; and the sealed blocks' known answers are made
# again in Python where it has its cryptography.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

one() {
	c=$1
	D=$ROOT/tmp/ventiseal$c
	rm -rf "$D"
	mkdir -p "$D/src/sub" "$D/src2" "$D/pub"
	echo "a sentence nobody else should read" > "$D/src/secret"
	head -c 300000 /dev/urandom > "$D/src/big"
	echo x > "$D/src/sub/unlikelyfilename"
	echo public > "$D/pub/a"
	cp -r "$D/src" "$D/src2/src"
	: > "$D/data"; : > "$D/index"; echo -n 1800000000000000 > "$D/time"
	echo 0000-1111 > "$D/badrecovery"
	with_timeout 100 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "sh /tests/venti/seal.sh /tmp/ventiseal$c 1739$c; echo halt > /dev/sysctl" > "$D/log" 2>&1 < /dev/null
	r=0
	want() {
		if grep -q -- "$2" "$D/log"; then echo "PASS: -c$c: $1"
		else echo "FAIL: -c$c: $1 (wanted: $2)"; r=1; fi
	}
	want "a ring that is not there" '^nosecret refused .*ring'
	want "a ring is not made over another" '^twice refused .*there already'
	want "a class that is not in the ring" '^noclass refused .*no class weekly'
	want "one key for a class in its period" '^keys-first 1$'
	want "the same files again add their dates and no contents" '^grew [0-9]\{1,4\}$'
	want "vacget -k" '^get ok'
	diff -r "$D/src" "$D/get/src" >/dev/null && echo "PASS: -c$c: the files are the same" || { echo "FAIL: -c$c: files differ"; r=1; }
	want "vacfs -k" '^vacfs same'
	want "without keys, it says it is sealed" '^nokey refused .*sealed under key'
	want "an archive not sealed is read as before" '^plain ok'
	want "and is refused where keys are asked for" '^plainkeys refused .*not sealed'
	want "a new key for a new period" '^keys-second 2$'
	want "which the machine reads with" '^newkey ok'
	want "but an earlier period, not by the machine alone" '^oldlocked refused .*not kept: ventikeys unlock'
	want "nor what a class of no period wrote" '^sensorlocked refused .*ventikeys unlock'
	want "each archive of which has a key of its own" '^sensorkeys 2$'
	want "nor with an old copy of the ring, whose secret has gone" '^oldcopy refused .*has not this machine'
	want "a recovery key reads the earlier period" '^oldkey ok'
	want "and what the machine never could" '^sensor ok'
	want "expire lists the key past its time" '^due 1$'
	want "and only lists" '^stillreads ok'
	want "a held key is not expired" '^due-held 0$'
	[ "$(grep -c '^due-held 0$' "$D/log")" = 2 ] && echo "PASS: -c$c: nor while one of two matters holds it" || { echo "FAIL: -c$c: hold"; r=1; }
	want "nor destroyed" '^destroyheld refused .*held for'
	want "released, it is destroyed" '^destroyed 1$'
	want "what it sealed cannot be read, and says when that was" '^expired refused .*destroyed on 2027-04-16'
	want "what others sealed can" '^other ok'
	want "a key kept 15 years" '^legal ok'
	grep -q ' legal from 2027-01-15 till 2028-01-15 until 2043-02-05 live local' "$D/ls" && echo "PASS: -c$c: dates past 2038" || { echo "FAIL: -c$c: dates"; cat "$D/ls"; r=1; }
	want "a clock put back changes nothing" '^clockback refused .*set the clock'
	want "a ring changed by hand" '^edited refused .*changed by'
	want "one change at a time" '^locked refused .*ring.new'
	want "no secret, no reading" '^lost refused .*recover'
	want "a recovery key that is none" '^badcode refused'
	want "a recovery key" '^code ok'
	want "gives it back" '^found ok'
	want "and so does the other" '^code2 ok'
	want "a ring keeps two slots" '^toofew refused .*keeps 2 slots'
	want "a slot is not added while it is locked" '^addlocked refused .*needs the ring unlocked'
	want "a slot for a security key" '^addslot ok'
	want "its name taken" '^sameslot refused .*already'
	want "the slots are listed with no secret" '^slots 3$'
	want "and nothing else is" '^stilllost refused .*unlock'
	want "the security key opens the ring" '^unlock ok'
	want "and the archive is read" '^unlocked ok'
	want "a slot is taken away" '^rmslot ok'
	want "and its recovery key opens nothing" '^oldcode refused .*recovery key'
	want "a slot opened by its name" '^unlockname ok'
	want "one that is no device's" '^unlocknone refused .*no slot recovery2 for a device'
	want "a new recovery key" '^newcode ok'
	want "a slot changed by hand" '^editslot refused'
	want "a public key put in place of the ring's" '^pubkey refused .*public key is not its private'
	want "nobody at the device" '^nobody refused .*no answer in 1 seconds'
	[ "$(cut -d' ' -f2,3 "$D/slots" | tr '\n' ,)" = "recovery2 recovery,yubi device,safe recovery," ] && echo "PASS: -c$c: ls lists them in order" || { echo "FAIL: -c$c: slots"; cat "$D/slots"; r=1; }
	want "a change of its secret that was stopped does no harm" '^stopped ok'
	want "to the next" '^gens 1$'
	want "the machine opens the current key" '^temp-local 1$'
	want "and, its period ended with nothing more archived, not after an expire" '^temp-later 0$'
	want "which destroys nothing" '^temp-kept 1$'
	want "read all the while its secret is changed" '^raced 0 of 60$'
	want "ran to its end" '^done$'
	if grep -aq 'a sentence nobody\|unlikelyfilename' "$D/data"; then echo "FAIL: -c$c: plaintext in the store"; r=1
	else echo "PASS: -c$c: no name or contents in the store"; fi
	grep -aq public "$D/data" && echo "PASS: -c$c: (and an archive not sealed is there to be seen)" || { echo "FAIL: -c$c: control"; r=1; }
	python3 - "$D" <<'PY' && echo "PASS: -c$c: no recovery key is in the ring's file, nor a destroyed key" || { echo "FAIL: -c$c: ring's file"; r=1; }
import sys
d=sys.argv[1]
secs=[l.replace('-','')[:64] for l in open(d+'/recovery').read().split()]
now=open(d+'/ring').read(); was=open(d+'/ring.before').read()
gone=[l.split() for l in now.splitlines() if l.startswith('key') and l.split()[2]=='daily' and l.split()[7]=='-']
old=[l.split()[7] for l in was.splitlines() if l.startswith('key '+gone[0][1])]
sys.exit(not(len(secs)==2 and all(len(x)==64 and x not in now+was for x in secs) and len(gone)==1 and len(old[0])==3232 and old[0] not in now))
PY
	if [ $r = 0 ]; then rm -rf "$D"; else echo "--- $D/log"; cat "$D/log"; fi
	return $r
}

O=$(mktemp -d)
one 1 > "$O/1" 2>&1 & p1=$!
one 0 > "$O/0" 2>&1 & p0=$!
rc=0
wait $p1 || rc=1
wait $p0 || rc=1
cat "$O/1" "$O/0"
rm -rf "$O"
if python3 -c 'import cryptography' 2>/dev/null; then
	for v in $(python3 "$ROOT/tests/host/venti_seal/model.py"); do
		grep -q "\"$v\"" "$ROOT/tests/venti_seal_test.b" || { echo "FAIL: a known answer is not Python's: $v"; rc=1; }
	done
	# sealed by keyslot(2) to a key Python made, and opened by Python
	D=$ROOT/tmp/keyslotseal
	mkdir -p "$D"
	python3 "$ROOT/tests/host/keyslot/model.py" key "$D" &&
	with_timeout 30 "$EMU" -r"$ROOT" /dis/tests/keyslot_test.dis -seal /tmp/keyslotseal/pk /tmp/keyslotseal/out > "$D/log" 2>&1 < /dev/null
	if python3 "$ROOT/tests/host/keyslot/model.py" open "$D"; then echo "PASS: what is sealed to a public key, Python opens"
	else echo "FAIL: sealed to a public key"; cat "$D/log"; rc=1; fi
	rm -rf "$D"
	python3 "$ROOT/tests/host/keyslot/model.py" | while read -r v; do
		grep -qF "\"$v\"" "$ROOT/tests/keyslot_test.b" || echo "$v"
	done | grep -q . && { echo "FAIL: a slot's known answer is not Python's"; rc=1; }
	[ $rc = 0 ] && echo "PASS: the known answers are Python's"
fi
exit $rc
