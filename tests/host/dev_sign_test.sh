#!/bin/sh
#
# dev_sign_test.sh — what docs/SIGNING.md tells a developer to do, done: a key
# made by audit-setup, in the user's name and in the place of one called audit;
# a program compiled, signed and checked; the fingerprint; and a system that
# trusts that key runs it, and not the same program unsigned.
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
T=tmp/dev_sign_test.$$
trap 'rm -rf "${ROOT:?}/${T:?}"' EXIT
cd "$ROOT" || exit 1
mkdir -p "$T/audit"
cat > "$T/hello.b" <<'B'
implement Hello;
include "sys.m";
include "draw.m";
Hello: module { init: fn(nil: ref Draw->Context, args: list of string); };
init(nil: ref Draw->Context, nil: list of string)
{
	sys := load Sys Sys->PATH;
	sys->print("R hello\n");
}
B
cat > "$T/s.sh" <<'B'
load std; autoload=std
cd $1
mkdir -p /usr/inferno/audit; bind -c $1/audit /usr/inferno/audit
auth/factotum
sleep 1
echo 'genkey proto=sign service=audit alg=mldsa87 owner=audit' > /mnt/factotum/ctl
run /lib/sh/audit-setup
cat /mnt/factotum/ctl > keys
echo R user `{cat /dev/user}
cat /mnt/audit/pubkey > me.pub
limbo hello.b
cp hello.dis plain.dis
auth/dissign hello.dis
echo R fingerprint `{sha1sum -2 384 < me.pub}
echo R not mine `{auth/dissign -n -k me.pub hello.dis plain.dis}
cat me.pub > '#Σ/signerkey'
$1/hello.dis
$1/plain.dis
B
# once it is strict nothing there is left to stop it with
"$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "sh /$T/s.sh /$T" </dev/null >"$T/log" 2>&1 & emu=$!
n=0; while [ $n -lt 60 ] && ! grep -q 'plain.dis: security' "$T/log" && kill -0 $emu 2>/dev/null; do sleep 1; n=$((n+1)); done
kill -9 $emu 2>/dev/null; wait $emu 2>/dev/null
rc=0
is() { what=$1; shift; if "$@"; then echo "PASS: $what"; else echo "FAIL: $what"; cat "$T/log"; rc=1; fi; }
r() { sed -n "s/^R $1 //p" "$T/log"; }
if command -v sha384sum >/dev/null; then h=$(sha384sum < "$T/me.pub"); else h=$(shasum -a 384 < "$T/me.pub"); fi
is "one key, in the user's name, in the place of the one before" [ -n "$(r user)" -a "$(sed -n 's/.*proto=sign.*owner=\([^ ]*\).*/\1/p' "$T/keys")" = "$(r user)" ]
is "the public key, and its fingerprint" [ -s "$T/me.pub" -a "$(r fingerprint | cut -c1-96)" = "${h%% *}" ]
is "the program is signed by it, and the other is not" [ "$(r 'not mine')" = plain.dis ]
is "where the key is trusted it runs" grep -qx 'R hello' "$T/log"
is "  and the unsigned one does not" grep -q 'plain.dis: security violation' "$T/log"
exit $rc
