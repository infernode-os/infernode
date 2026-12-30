#!/bin/sh
#
# ndb_local_test.sh — the user's site file, ~/.infernode/lib/ndb/local,
# is what cs answers from in a login session, and a change to it is
# taken on refresh.
#
# The login profile starts ndb/cs before it binds $infhome/lib/ndb over
# /lib/ndb, so cs started with no lib/ndb/local, fell back to the
# shipped service maps, and a refresh only reopened those: a host the
# user had named was "cs: unknown host" in every session, whatever was
# written to /net/cs.
#
# Runs the real login profile (sh -l) with HOME a scratch directory
# whose lib/ndb/local names one host, then, in that session: the host
# and a port name from the chained database files (rstyx) resolve; the
# file rewritten with another address and a refresh give the new one;
# the file removed and a refresh, the host unknown and the shipped port
# names still there.
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/sh.dis" ] || { echo "SKIP: dis tree not built"; exit 77; }

H=$(mktemp -d)
OUT=$(mktemp)
EMUPID=
trap 'rm -rf "$H" "$OUT"; [ -n "$EMUPID" ] && kill "$EMUPID" 2>/dev/null; true' EXIT HUP INT TERM
mkdir -p "$H/.infernode/lib/ndb"
printf 'database=\n\tfile=/lib/ndb/local\n\tfile=/lib/ndb/dns\n\tfile=/lib/ndb/inferno\n\tfile=/lib/ndb/common\n\nip=10.9.8.7\tsys=ndbtesthost\n' \
	> "$H/.infernode/lib/ndb/local"

# The checks run as sh -l's command, after the profile; emu does not
# exit after the profile's services start: wait for the marker, then
# stop it.
HOME="$H" "$EMU" -c0 -r"$ROOT" /dis/sh.dis -l -c "
	echo R_FIRST \`{ndb/csquery 'tcp!ndbtesthost!9' >[2=1]}
	echo R_PORT \`{ndb/csquery 'tcp!ndbtesthost!rstyx' >[2=1]}
	echo 'ip=10.9.8.6	sys=ndbtesthost' > /lib/ndb/local
	echo -n refresh > /net/cs
	echo R_CHANGED \`{ndb/csquery 'tcp!ndbtesthost!9' >[2=1]}
	rm /lib/ndb/local
	echo -n refresh > /net/cs
	echo R_GONE \`{ndb/csquery 'tcp!ndbtesthost!9' >[2=1]}
	echo R_SHIPPED \`{ndb/csquery 'tcp!127.0.0.1!rstyx' >[2=1]}
	echo '=== NDBLOCAL DONE'" \
	</dev/null >"$OUT" 2>&1 &
EMUPID=$!
i=0
while [ $i -lt 60 ] && ! grep -q '=== NDBLOCAL DONE' "$OUT"; do
	sleep 1
	i=$((i + 1))
done

status=0
if ! grep -q '=== NDBLOCAL DONE' "$OUT"; then
	tail -20 "$OUT"
	echo "FAIL: the profile did not finish"
	exit 1
fi

# check NAME WANT WHAT: the R_NAME line holds WANT
check() {
	line=$(grep "^R_$1 " "$OUT")
	case "$line" in
	*"$2"*)	echo "PASS: $3" ;;
	*)	echo "FAIL: $3: got '${line#R_$1 }', want '$2'"; status=1 ;;
	esac
}
check FIRST '10.9.8.7!9' "a host in ~/.infernode/lib/ndb/local resolves in a login session"
check PORT '10.9.8.7!6668' "port names from the files its database= names resolve (rstyx)"
check CHANGED '10.9.8.6!9' "the file changed, a refresh gives the new address"
check GONE 'unknown host' "the file removed, a refresh forgets the host"
check SHIPPED '127.0.0.1!6668' "the file removed, the shipped port names remain"

[ $status -eq 0 ] && echo "ndb_local_test: PASS"
exit $status
