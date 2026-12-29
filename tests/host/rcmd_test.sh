#!/bin/bash
#
# tests/host/rcmd_test.sh
#
# rcmd(1) to a listen(1) with rstyxd(8) in the same emulator, with keys
# made for the test under a /usr of its own:
#   - each argument reaches the command as it was given.  They were joined
#     with blanks, and "rcmd host rm 'my file'" removed my and file;
#     "rcmd host sh -c 'echo one; echo two'" ran echo with nothing
#   - a command given as one argument is still taken apart at its blanks
#   - the certificate named for the machine, tcp!host, is used if there is
#     one, as the manual page says; only default was looked at
#   - an unknown command, a refused dial and no certificate at all fail
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in dis/rcmd.dis dis/auxi/rstyxd.dis dis/auth/mkauthinfo.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
PORT=${PORT:-17191}
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/rcmd.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
cat > "$D/run.sh" <<EOF
load std
user=\`{cat /dev/user}
mkdir -p $T/usr/\$user/keyring $T/w
bind -b $T/usr /usr
k=/usr/^\$user^/keyring
auth/createsignerkey -f \$k/signer \$user-signer
auth/mkauthinfo -k 'key=signer' \$user \$k/default
listen -R 100 -a aes_256_gcm 'tcp!*!$PORT' auxi/rstyxd >[2] /dev/null &
sleep 1
a='tcp!127.0.0.1!$PORT'
fn st { if {\$*} {echo status ok} {echo status failed} }
echo x > '$T/w/my file'; echo x > $T/w/my; echo x > $T/w/file
echo '<<< args >>>'; rcmd \$a echo 'a  b' c 'it''s'
echo '<<< rm >>>'; rcmd \$a rm '$T/w/my file'; ls $T/w
echo '<<< sh >>>'; rcmd \$a sh -c 'echo one; echo two'
echo '<<< line >>>'; rcmd \$a 'echo as one'
echo '<<< nocmd >>>'; st rcmd \$a nosuchcommand
echo '<<< nodial >>>'; st rcmd 'tcp!127.0.0.1!1' echo hi
mv \$k/default \$k/\$a
echo '<<< machine >>>'; rcmd \$a echo by name
mv \$k/\$a \$k/other
echo '<<< nocert >>>'; st rcmd \$a echo hi
echo '<<< end >>>'
echo halt > /dev/sysctl
EOF
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
rc=0
part() { awk -v n="<<< $1 >>>" '$0 == n { on = 1; next } /^<<< / { on = 0 } on' "$D/out"; }
is() {	# part what wanted
	got=$(part "$1")
	if [ "$got" = "$3" ]; then echo "PASS: $2"; else echo "FAIL: $2: got: $got"; rc=1; fi
}
failed() {
	if part "$1" | grep -q '^status failed$'; then echo "PASS: $2"; else echo "FAIL: $2: got: $(part "$1")"; rc=1; fi
}
is args "arguments reach the command as given" "a  b c it's"
is rm "rm of 'my file' removes that file alone" "$T/w/file
$T/w/my"
is sh "sh -c runs its script" "one
two"
is line "a command given as one argument is taken apart" "as one"
failed nocmd "an unknown command fails"
failed nodial "a refused dial fails"
is machine "the certificate named for the machine is used" "by name"
failed nocert "no certificate fails"
grep -q '^<<< end >>>$' "$D/out" || { echo "FAIL: the script did not finish"; cat "$D/out"; rc=1; }
exit $rc
