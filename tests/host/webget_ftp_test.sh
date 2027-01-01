#!/bin/bash
#
# tests/host/webget_ftp_test.sh
#
# The webget service's ftp (appl/svc/webget/ftp.b) against a fake server
# (tests/host/webget/fake_ftp.py): a file fetched whole; a file the server
# has not got refused with its reason; a transfer the server says it cut
# off is an error (what had come was given as the file); a server whose
# PASV reply names another machine does not have that machine dialled (it
# was, whatever it named, and what it said given as the file).
#
# Skips (exit 77) when there is no emulator, no python3, or no 127.0.0.2.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
python3 -c "import socket; socket.create_server(('127.0.0.2', 0))" 2>/dev/null ||
	{ echo "SKIP: 127.0.0.2 is not an address here"; exit 77; }
D=$(mktemp -d)
PID=
trap 'kill $PID 2>/dev/null; rm -rf "$D"' EXIT
mkdir "$D/svc"
python3 -I "$ROOT/tests/host/webget/fake_ftp.py" >"$D/log" 2>"$D/err" &
PID=$!
for i in $(seq 50); do [ -s "$D/log" ] && break; sleep 0.1; done
read -r A B < "$D/log"
[ -n "$B" ] || { echo "FAIL: the fake server did not start: $(cat "$D/err")"; exit 1; }
with_timeout 60 "$EMU" -r"$ROOT" /dis/sh.dis -c "path=(/dis /dis/cmd .)
bind -c '#U*'$D/svc /services/webget
echo '<whole>'; /tests/webgetcli.dis ftp://127.0.0.1:$A/a.txt
echo '<missing>'; /tests/webgetcli.dis ftp://127.0.0.1:$A/missing.txt
echo '<cut>'; /tests/webgetcli.dis ftp://127.0.0.1:$A/cut.txt
echo '<other>'; /tests/webgetcli.dis ftp://127.0.0.1:$B/a.txt
echo '<end>'
echo halt > /dev/sysctl
" </dev/null >"$D/out" 2>&1
part() { awk -v m="<$1>" '$0 == m {p=1; next} /^<[a-z]*>$/ {p=0} p' "$D/out"; }
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
[ "$(part whole | grep -c 'a line of the file')" = 3 ]; check $? "a file comes whole" "$(part whole)"
part missing | grep -q 'failed: .*550 no such file'; check $? "a file that is not there, with the reason" "$(part missing)"
part cut | grep -q 'failed: .*426'; check $? "a transfer cut off is an error" "$(part cut)"
! grep -q DIALLED "$D/log" && ! part other | grep -q 'another machine'
check $? "no machine but the server is dialled" "$(part other)"
grep -q '^<end>$' "$D/out"; check $? "webget goes on" "$(tail -5 "$D/out"; tail -5 "$D/svc/webget.log")"
[ $rc = 0 ] && echo "PASS: webget_ftp_test"
exit $rc
