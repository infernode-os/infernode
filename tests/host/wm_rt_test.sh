#!/bin/sh
#
# wm_rt_test.sh — wm/rt, the Dis module manager, under wm/wm, driven by
# the pointer (tests/rt/drive.sh): a module opened, set Must compile,
# written, and its data shown.
#
#   - the file has the flag, and nothing else of it is changed: it was
#     opened to read only, the write failed unseen and the window said
#     the module was MustCompile
#   - Sign module signs it with the key factotum has, as sign(3) wants it; a
#     change written after takes the signature off
#   - a module with no type descriptors has its data shown: it ended wm/rt
#
# Skips (exit 77) with no SDL emulator, or the programs not built.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/rt.dis dis/wm/wm.dis dis/echo.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_rt_test.$$
D="$ROOT/$T"
mkdir -p "$D/echo" "$D/none" "$D/bad"
trap '[ -n "${KEEP:-}" ] || rm -rf "$D"' EXIT
cd "$ROOT"
failed=0

drive() {
	SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g700x500 -r"$ROOT" \
		/dis/sh.dis -c "wm/wm sh /tests/rt/${3:-drive}.sh /$T/$1" </dev/null >"$D/$1.log" 2>&1 || true
	if ! grep -q '^R done' "$D/$1.log" || grep -q Broken "$D/$1.log"; then
		echo "FAIL: $2"; cat "$D/$1.log"; failed=1
	else
		echo "PASS: $2"
	fi
}

cp dis/echo.dis "$D/echo/echo.dis"
drive echo "a module opened, written and its data shown"
if python3 -I - dis/echo.dis "$D/echo/echo.dis" <<'PY'
import sys
a, b = (open(f, 'rb').read() for f in sys.argv[1:])
# the runtime flags come after the magic number's four bytes, in one or
# two; MustCompile is their low bit
i = 4 if a[4] & 0xC0 == 0 else 5
sys.exit(b != a[:i] + bytes([a[i] ^ 1]) + a[i+1:])
PY
then echo "PASS: the file has the flag, and is otherwise as it was"
else echo "FAIL: the file has not the flag alone changed"; failed=1
fi

# a header with no counts, no code, no types, no data; its name and source
printf '\300\014\200\060\0\0\0\0\0\0\0\0\0N\0/x.b\0' >"$D/none/n.dis"
drive none "a module with no types"

cp dis/echo.dis "$D/bad/echo.dis"
drive bad "a file that is no module opened after one that is" bad
if [ "$(sed -n 's/^R windows //p' "$D/bad.log" | wc -w)" -eq 5 ]; then echo "PASS: that is said in the window"
else echo "FAIL: the windows are '$(sed -n 's/^R windows //p' "$D/bad.log")', not one"; failed=1
fi
if grep -q 'module	Echo' "$D/bad/echo.s" 2>/dev/null; then echo "PASS: the module before it is there still, to write"
else echo "FAIL: the module opened before the failure was not written"; failed=1
fi

# Sign module: dissign(8)'s signature, which sign(3) takes
mkdir -p "$D/sign" "$D/nokey"
cp dis/echo.dis "$D/sign/echo.dis"; cp dis/echo.dis "$D/nokey/echo.dis"; : >"$D/sign/key"
drive sign "a module signed, and changed after" sign &
drive nokey "one not signed, for want of a key" sign &
wait
for i in sign nokey; do grep -q '^R done' "$D/$i.log" && ! grep -q Broken "$D/$i.log" || failed=1; done
check() { what=$1; shift; if "$@"; then echo "PASS: $what"; else echo "FAIL: $what"; cat "$D/sign.log"; failed=1; fi; }
# the flags, in one byte or two, come after the magic number
same() {
	python3 -I - dis/echo.dis "$@" <<'PY'
import sys
a, s, c = (open(f, 'rb').read() for f in sys.argv[1:4])
i = 4 if a[4] & 0xC0 == 0 else 5
must = a[:i] + bytes([a[i] ^ 1]) + a[i+1:]
if sys.argv[4] == 'signed':
	n = int.from_bytes(s[4:8], 'big') & 0x3fffffff
	ok = s[:4] != a[:4] and s[8+n:] == must[4:]
else:
	ok = s == must
sys.exit(not (ok and c == a))
PY
}
check "with a key: signed by it" grep -qx "R unsigned /$T/sign/echo.dis" "$D/sign.log"
check "  with the change not written yet, and nothing else; not signed once changed" same "$D/sign/signed.dis" "$D/sign/changed.dis" signed
check "with none: not signed" same "$D/nokey/signed.dis" "$D/nokey/changed.dis" not
"$EMU" -c0 -r"$ROOT" /dis/sh.dis -c "load std; cat /$T/sign/zoe.pub > '#Σ/signerkey'; for i in signed echo changed {/$T/sign/\$i.dis R \$i loaded}" </dev/null >"$D/sign.log" 2>&1 || true
check "sign(3) loads the one signed" grep -qx 'R signed loaded' "$D/sign.log"
check "  and not the others" sh -c '[ "$(grep -c "^R " "$1")" = 1 ] && grep -q "echo.dis: security violation" "$1" && grep -q "changed.dis: security violation" "$1"' - "$D/sign.log"

[ $failed = 0 ] && echo "ALL PASS"
exit $failed
