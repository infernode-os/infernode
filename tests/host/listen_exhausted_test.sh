#!/bin/sh
#
# listen_exhausted_test.sh - listen(1) and styxlisten when the system has
# no descriptor left for a call.  A client opens connections until there
# are none (the emulator is held to 128) and closes them: the listener
# must take the next call.  Each ended at the first call it could not
# take, so whoever could connect ended the service for everybody.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }
for f in dis/listen.dis dis/styxlisten.dis dis/export.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

P="$ROOT/.listen_exhausted_test"
PID=
trap 'rm -f "$P".*; [ -z "$PID" ] || kill $PID 2>/dev/null || true' EXIT
failed=0

# try NAME COMMAND: COMMAND announces tcp!127.0.0.1!PORT
try() {
	port=$(freeport)
	{
		echo "load std"
		echo "$2" | sed "s/PORT/$port/"
		echo "sleep 60"
	} > "$P.sh"
	(ulimit -n 128; exec "$EMU" -c1 -r"$ROOT" /dis/sh.dis /.listen_exhausted_test.sh) </dev/null >"$P.log" 2>&1 &
	PID=$!
	if python3 - "$port" "$1" <<'PY'
import socket, struct, sys, time
port, name = int(sys.argv[1]), sys.argv[2]
tversion = struct.pack('<IBHI', 19, 100, 0xffff, 8192) + struct.pack('<H', 6) + b'9P2000'

def served(wait):
    "a call is answered: echoed, or its Tversion with an Rversion"
    try:
        s = socket.create_connection(('127.0.0.1', port), wait)
        s.settimeout(wait)
        s.sendall(tversion)
        r = s.recv(19)
        s.close()
        return len(r) > 4 and (r == tversion or r[4] == 101)
    except OSError:
        return False

def within(secs):
    end = time.time() + secs
    while time.time() < end:
        if served(2):
            return True
        time.sleep(0.2)
    return False

if not within(20):
    sys.exit("%s: did not start" % name)
held = []
for i in range(200):
    try:
        held.append(socket.create_connection(('127.0.0.1', port), 1))
    except OSError:
        break
time.sleep(1)
for s in held:
    s.close()
if not within(15):
    sys.exit("%s: takes no call after %d connections were opened and closed" % (name, len(held)))
print("PASS: %s: takes calls again after %d connections" % (name, len(held)))
PY
	then
		if ! grep -q "trying again" "$P.log"; then
			echo "FAIL: $1: never ran out, so nothing was tested"; failed=1
		fi
	else
		echo "FAIL: $1"; sed 's/^/	/' "$P.log" | tail -5; failed=1
	fi
	kill $PID 2>/dev/null || true
	wait $PID 2>/dev/null || true
	PID=
}

try listen "listen -A 'tcp!127.0.0.1!PORT' {cat}"
try styxlisten "styxlisten -A 'tcp!127.0.0.1!PORT' export /lib"

[ $failed = 0 ] && echo "listen_exhausted_test: passed"
exit $failed
