#!/bin/bash
#
# wm/logon's unlock with the face or fingerprint (docs/PHONE-PEER-PLAN.md
# 1.4), booted as lib/lucifer/boot.sh boots, with tests/fakebio.b as the
# phone's biometric store and tests/logon/bio.sh typing at it; four boots
# of one home:
#   1. first boot: the password set, the face offered and taken: the
#      store holds the password in slot secstore, the flag is in the
#      user's lib, the screen's done
#   2. the face accepted: unlocked with nothing typed
#   3. the face refused: the password field, the password unlocks, the
#      face offered again and declined; the store as it was
#   4. no biometrics: the password unlocks, nothing offered
# No password is written to a file but the fake's store (the phone's own,
# in its secure hardware); the flag holds none.  Needs the SDL emulator.
#
. "$(dirname "$0")/common.sh"
set -u
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
strings "$EMU" 2>/dev/null | grep -q SDL_Init || { echo "SKIP: $EMU is a headless build"; exit 77; }
for f in dis/wm/logon.dis dis/tests/fakebio.dis dis/scap.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
T=tmp/logon_bio_test.$$
mkdir -p "$ROOT/$T/home"
madephone=
[ -d "$ROOT/phone" ] || { mkdir "$ROOT/phone"; madephone=1; }
trap '[ -n "${KEEP:-}" ] || rm -rf "$ROOT/$T"; [ -n "$madephone" ] && rmdir "$ROOT/phone" 2>/dev/null; true' EXIT
fails=0
pass(){ echo "PASS: $1"; }
fail(){ echo "FAIL: $1"; fails=$((fails+1)); }

# boot <phase> <fakebio mode>
boot(){
	CNSAMODE= CNSATLS= SDL_VIDEODRIVER=dummy HOME="$ROOT/$T/home" with_timeout 150 "$EMU" -c1 \
		-pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" \
		/dis/sh.dis -l -c "bind '#s' /phone; /dis/tests/fakebio.dis $2 /n/local$ROOT/$T/biostore; phase=$1; run /lib/lucifer/boot.sh & bind -c /$T /tmp; run /tests/logon/bio.sh" \
		</dev/null >"$ROOT/$T/$1.log" 2>&1 || true
	grep -q '^R done' "$ROOT/$T/$1.log" || { echo "  ($1 did not finish)"; grep -v '^fs:' "$ROOT/$T/$1.log" | tail -8 | sed 's/^/    /'; }
}
flag=$(echo "$ROOT/$T/home/.infernode/usr"/*/lib/biounlock)
store="$ROOT/$T/biostore"

boot setpw allow
grep -q '^R unlocked' "$ROOT/$T/setpw.log" && pass "first boot: the password set, unlocked" || fail "first boot: not unlocked"
grep -qx 'secstore bioTest-pass1' "$store" 2>/dev/null && pass "the face taken: the password in slot secstore" || fail "the store: $(cat "$store" 2>/dev/null)"
flag=$(ls "$ROOT/$T/home/.infernode/usr"/*/lib/biounlock 2>/dev/null | head -1)
[ -n "$flag" ] && pass "the flag in the user's lib" || fail "no flag"
[ -n "$flag" ] && ! grep -q bioTest "$flag" && pass "the flag holds no password" || fail "the flag: $(cat "$flag" 2>/dev/null)"

boot auto allow
grep -q '^R unlocked' "$ROOT/$T/auto.log" && grep -q 'retrieve secstore ok' "$store.log" && pass "the face accepted: unlocked with nothing typed" || fail "the face accepted: not unlocked"

cp "$store" "$ROOT/$T/before"
boot deny deny
grep -q 'retrieve secstore refused' "$store.log" && pass "the face refused" || fail "the face not asked"
grep -q '^R unlocked' "$ROOT/$T/deny.log" && pass "the password unlocks after it" || fail "the password did not unlock"
cmp -s "$store" "$ROOT/$T/before" && pass "declined: the store as it was" || fail "declined: the store changed"

before=$(wc -l < "$store.log")
boot nobio unsupported
grep -q '^R unlocked' "$ROOT/$T/nobio.log" && pass "no biometrics: the password unlocks" || fail "no biometrics: not unlocked"
[ "$(wc -l < "$store.log")" -eq "$before" ] && pass "no biometrics: nothing asked or stored" || fail "no biometrics: the store was used"

[ $fails -eq 0 ] && echo "logon_bio_test: PASS" || { echo "logon_bio_test: $fails FAILED"; exit 1; }
