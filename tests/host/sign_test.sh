#!/bin/sh
#
# sign_test.sh — modules held to a signature, sign(3): the attacks of
# tests/host/sign/st.b (every byte of a signed module changed in turn, another
# key, no signature, one for another text, a file altered on the disk, a key
# added once the keys are locked, modules put under a running program), with
# the JIT and without.  sign_board.py has them in the native kernel.
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
T=tmp/sign_test.$$
trap 'rm -rf "${ROOT:?}/${T:?}"' EXIT
cd "$ROOT" || exit 1
for c in 0 1; do
	mkdir -p "$T/$c/s"
	for m in v1 v2 st; do
		"$LIMBO" -Imodule -Itests/host/sign -o "$T/$c/s/$m.dis" "tests/host/sign/$m.b" || exit 1
	done
	with_timeout 180 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "bind -c /$T/$c /tmp; bind -a '#c' /dev; /tmp/s/st.dis; echo halt > /dev/sysctl" < /dev/null > "$T/$c/log" 2>&1 &
done
wait
rc=0
for c in 0 1; do
	sed -n -e "s/^pass  */PASS: -c$c: /p" -e "s/^FAIL  */FAIL: -c$c: /p" "$T/$c/log"
	if grep -q '^RESULT pass [1-9][0-9]* fail 0$' "$T/$c/log"; then echo "PASS: -c$c: all of them"; else echo "FAIL: -c$c: $(tail -n 5 "$T/$c/log")"; rc=1; fi
done
exit $rc
