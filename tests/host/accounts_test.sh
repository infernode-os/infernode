#!/bin/bash
#
# tests/host/accounts_test.sh
#
# The programs that make accounts, on a keyfs(4) of the test's own.
# auth/createuser's file /chan/createuser answers a request it cannot do
# with the reason and goes on serving: a name such as .. ended it, and no
# account could be made after.  auth/convpasswd (changelogin(8)) leaves out,
# and says, a line whose hash is none (it died on it) or whose expiry is no
# number (it made an account that never expires), does the rest and fails;
# and says no login takes the hashes it copies.  2fa(8) fails when it fails.
#
# Skips (exit 77) when there is no emulator or no python3.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/accounts.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
mkdir -p "$D/mnt/keys"
echo 'a master key' > "$D/nvram"
: > "$D/keys"
python3 - "$D" <<'EOF'
import base64, hashlib, sys
h = base64.b64encode(hashlib.sha1(b'an old password').digest()).decode()
open(sys.argv[1] + '/pw', 'w').write(
    'bob:%s:1900000000:x\ncarol:!!!:1900000000:x\ndave:%s:soon:x\nnonsense\nerin:%s:1900000001:x\n' % (h, h, h))
EOF
cat > "$D/run.sh" <<EOF
load std
bind -c '#s' /chan
bind -bc $T/mnt /mnt
cd $T
auth/keyfs -n nvram keys
auth/createuser
fn mk { n=\$1; what=\$2; if {sh -c 'echo -n '^\${quote \$what}^' > /chan/createuser' >[2] \$n.err} {echo \$n ok} {echo \$n failed} }
mk new 'alice secretpw'
mk again 'alice secretpw'
mk dots '.. secretpw'
mk slash 'a/b secretpw'
mk args 'onlyname'
mk after 'frank secretpw'
if {auth/convpasswd pw >[2] conv.err} {echo conv ok} {echo conv failed}
for u in alice bob carol dave erin frank {
	if {ftest -e /mnt/keys/\$u} {echo user \$u \`{cat /mnt/keys/\$u/expire} \${hd \${tl \${tl \${tl \${tl \${tl \`{ls -l /mnt/keys/\$u/secret}}}}}}}} {echo user \$u none}
}
if {2fa enroll >[2] /dev/null </dev/null} {echo enroll ok} {echo enroll failed}
if {2fa nosuch >[2] /dev/null} {echo usage ok} {echo usage failed}
echo END
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
has() { grep -q "$1" "$D/out"; }
has '^new ok$' && has '^user alice [0-9]'
check $? "createuser makes an account" "$(cat "$D/new.err")"
has '^again failed$' && grep -q 'already exists' "$D/again.err"
check $? "and says one is there already" "$(cat "$D/again.err")"
has '^dots failed$' && grep -q 'bad user name' "$D/dots.err" && has '^slash failed$' && grep -q 'bad user name' "$D/slash.err"
check $? "a name that is a path is refused, saying so" "$(cat "$D/dots.err" "$D/slash.err")"
has '^after ok$' && has '^user frank [0-9]'
check $? "createuser goes on after requests it refuses" "$(cat "$D/after.err")"
has '^user bob 1900000000 20' && has '^user erin 1900000001 20'
check $? "convpasswd makes the accounts of the lines that are right" "$(grep ^user "$D/out")"
has '^user carol none$' && has '^user dave none$'
check $? "and none of those that are not" "$(grep ^user "$D/out")"
has '^conv failed$' && [ "$(grep -c 'pw:[234]: invalid format' "$D/conv.err")" -eq 3 ]
check $? "saying which, and failing" "$(cat "$D/conv.err")"
grep -q 'no login takes' "$D/conv.err"
check $? "and that the passwords must be set again" "$(cat "$D/conv.err")"
has '^enroll failed$' && has '^usage failed$'
check $? "2fa fails when it fails" "$(grep 'enroll\|usage' "$D/out")"
has '^END$'
check $? "every command ended" "$(tail -3 "$D/out")"
[ $rc = 0 ] && echo "PASS: accounts_test"
exit $rc
