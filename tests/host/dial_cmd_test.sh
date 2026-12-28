#!/bin/bash
#
# tests/host/dial_cmd_test.sh
#
# dial(1), listen(1)'s complement, against a listen in the same emulator:
#   - the command has the connection as its input and output, with $net set
#   - it fails if its command does.  "dial addr nosuchcmd" printed that
#     there is no such command and succeeded
#   - a refused dial, a bad address and an empty key name fail, the last
#     with the usage: it was a nil dereference, in the grid's listeners too
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/dial.dis" ] || { echo "SKIP: dial not built"; exit 77; }
PORT=${PORT:-17195}
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/dialcmd.XXXXXX")
trap 'rm -rf "$D"' EXIT
cat > "$D/run.sh" <<EOF
load std
listen -A 'tcp!*!$PORT' {echo from the server; cat >/dev/null >[2=1]} &
sleep 1
a='tcp!127.0.0.1!$PORT'
fn st { if {\$*} {echo status ok} {echo status failed} }
echo '<<< io >>>'; st dial -A \$a {read >[1=2]; echo \$net >[1=2]}
echo '<<< nocmd >>>'; st dial -A \$a nosuchcommand
echo '<<< fails >>>'; st dial -A \$a {cat /nosuchfile}
echo '<<< refused >>>'; st dial -A 'tcp!127.0.0.1!1' echo
echo '<<< bad >>>'; st dial -A junk echo
echo '<<< nokey >>>'; st dial -k '' \$a echo
echo '<<< grid >>>'
st grid/reglisten -f '' 'tcp!*!17199' echo
st grid/regstyxlisten -f '' 'tcp!*!17199' echo
st grid/register -k '' echo
echo '<<< end >>>'
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tmp/${D##*/}/run.sh" </dev/null >"$D/out" 2>&1
rc=0
part() { awk -v n="<<< $1 >>>" '$0 == n { on = 1; next } /^<<< / { on = 0 } on' "$D/out"; }
has() {	# part what pattern
	if part "$1" | grep -q -- "$3"; then echo "PASS: $2"; else echo "FAIL: $2: got: $(part "$1")"; rc=1; fi
}
has io "the command reads what the far end says" '^from the server$'
has io "\$net is the connection's directory" '^/net/tcp/[0-9]*$'
has io "and dial succeeds with it" '^status ok$'
has nocmd "a command that is not there: dial fails" '^status failed$'
has fails "a command that fails: dial fails" '^status failed$'
has refused "a refused dial fails" '^status failed$'
has bad "a bad address fails" '^status failed$'
has nokey "an empty key name is told the usage" '^usage: dial'
if [ "$(part grid | grep -ci '^usage')" = 3 ]; then echo "PASS: by the grid's listeners too"; else echo "FAIL: the grid's: $(part grid)"; rc=1; fi
grep -q '^<<< end >>>$' "$D/out" || { echo "FAIL: the script did not finish"; cat "$D/out"; rc=1; }
exit $rc
