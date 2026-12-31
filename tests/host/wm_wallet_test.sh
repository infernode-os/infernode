#!/bin/sh
#
# wm_wallet_test.sh — what wm/wallet shows of an account is that
# account's and the wallet's, by pixel, under wm/wm on a wallet of files
# (tests/wallet/drive.sh):
#
#   - the network is the one the wallet is on: the box went back to the
#     first of its list, a test network, at each click on an account,
#     while a payment would have been made on the wallet's
#   - a network the wallet refuses is not shown as chosen
#   - a balance that comes after another account was chosen is not shown
#     as that one's
#   - a payment's form says which network it will be made on (it did not),
#     one changed by another program while the form is up is not paid on
#     before the form shows it, and a payment queued on another network
#     than the form's is not approved
#
# Skips (exit 77) with no SDL emulator, or the programs not built.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wallet.dis dis/wm/wm.dis dis/memfs.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_wallet_test.$$
D="$ROOT/$T"
mkdir -p "$D"
LOG=$(mktemp)
trap 'rm -f "$LOG"; rm -rf "$D"' EXIT
cd "$ROOT"
SDL_VIDEODRIVER=dummy with_timeout 90 "$EMU" -c1 -g700x500 -r"$ROOT" \
	/dis/sh.dis -c "wm/wm sh /tests/wallet/drive.sh /$T" </dev/null >"$LOG" 2>&1 || true
if ! grep -q '^R done' "$LOG"; then
	echo "FAIL: the drive did not finish"
	cat "$LOG"
	exit 1
fi

failed=0
# the pixels that differ between two screens in the network's row or the
# balance's two
differ() {
	case $3 in
	payment)	set -- "$1" "$2" 196 96 520 120 ;;
	network)	set -- "$1" "$2" 300 12 520 32 ;;
	balance)	set -- "$1" "$2" 200 148 520 184 ;;
	esac
	python3 -I - "$D/$1.img" "$D/$2.img" "$3" "$4" "$5" "$6" <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1]); b = p9img2png.load(sys.argv[2])
x0, y0, x1, y1 = map(int, sys.argv[3:7])
print(sum(1 for y in range(y0, y1) for x in range(x0, x1) if a.px(x, y) != b.px(x, y)))
PY
}
n=$(differ base sepolia network)
if [ "$n" -gt 50 ]; then echo "PASS: the network shown is the wallet's ($n pixels)"
else echo "FAIL: the same network shown whichever the wallet is on"; failed=1; fi
n=$(differ sepolia refused network)
if [ "$n" -eq 0 ]; then echo "PASS: a network the wallet refused is not shown as chosen"
else echo "FAIL: a network the wallet refused is shown as chosen ($n pixels)"; failed=1; fi
n=$(differ sepolia late balance)
if [ "$n" -eq 0 ]; then echo "PASS: another account's late balance is not shown"
else echo "FAIL: another account's late balance is shown ($n pixels)"; failed=1; fi
n=$(differ paybase paysepolia payment)
if [ "$n" -gt 50 ]; then echo "PASS: a payment's form shows the network ($n pixels)"
else echo "FAIL: a payment's form is the same on either network ($n pixels)"; failed=1; fi
is() {
	got=$(sed -n -e "s/^R $1 //p" -e "s/^R $1\$//p" "$LOG")
	if [ "$got" = "$2" ]; then echo "PASS: $3"
	else echo "FAIL: $3 ($1: '$got', not '$2')"; failed=1; fi
}
is paid '5 0xabc' "a payment is sent"
is changed '' "the network changed under the form: nothing sent"
is again '5 0xabc' "sent again, it is"
is 'asked 8453' 'approve 7' "queued on the form's network: approved"
is 'asked 1' '' "queued on another: not"
[ $failed = 0 ] && echo "ALL PASS"
exit $failed
