#!/bin/sh
#
# veltro_chatonly_test.sh — with no tool server (chat only), the agent's
# reply is shown once.
#
# veltrosrv streams a reply onto the session's text as it arrives, then
# adds what the parsed reply holds that the stream did not.  With no tools
# the parsed reply carries the prefill marker ("[Veltro] ") the stream
# never had, and the comparison missed it: the reply went onto text a
# second time, whole, marker and all ("ping", then "[Veltro] ping"), and
# every client of text (veltro, Xenith's Agent, lucibridge) showed it
# twice.
#
# Against the scripted model of agentloop_characterization_test.sh: one
# line (text_only) and a reply of several lines in markdown
# (markdown_reply), each through veltro's standard output and through
# the session's text file read directly.
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltro.dis dis/veltro/veltrosrv.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

WORK=$(mktemp -d)
mkdir -p "$ROOT/tmp"
SCRIPT="$ROOT/tmp/.veltro-chatonly.$$.sh"
SERVER_PID=
EMU_PID=
cleanup() {
	[ -n "$EMU_PID" ] && kill -9 "$EMU_PID" 2>/dev/null
	[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
	rm -rf "$WORK" "$SCRIPT"
	true
}
trap cleanup EXIT HUP INT TERM

python3 -I "$ROOT/tests/host/agentloop/mock_openai.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")

# No tools9p: the agent is chat only.  Markers around each output.
cat > "$SCRIPT" <<EOF
load std
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock
echo R_CLI1_BEGIN
/dis/veltro/veltro.dis 'SCENARIO:text_only go' >[2] /dev/null
echo R_CLI1_END
echo R_CLI2_BEGIN
/dis/veltro/veltro.dis 'SCENARIO:markdown_reply go' >[2] /dev/null
echo R_CLI2_END
/dis/veltro/veltrosrv.dis >[2] /dev/null
id=\`{cat /mnt/veltro/new}
echo 'SCENARIO:text_only go' > /mnt/veltro/\$id/input
echo R_TEXT_BEGIN
cat /mnt/veltro/\$id/text
echo R_TEXT_END
echo DRIVER_DONE
EOF

OPENAI_API_KEY=test "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tmp/$(basename "$SCRIPT")" > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
while [ $i -lt 120 ] && ! grep -q '^DRIVER_DONE' "$WORK/emu.log" 2>/dev/null; do
	sleep 1
	i=$((i + 1))
done
grep -q '^DRIVER_DONE' "$WORK/emu.log" || { tail -20 "$WORK/emu.log"; echo "FAIL: the driver did not finish"; exit 1; }

section() { sed -n "/^R_$1_BEGIN/,/^R_$1_END/p" "$WORK/emu.log"; }

status=0
# once NAME PHRASE WHAT: PHRASE appears exactly once in section NAME, and
# the prefill marker not at all
once() {
	n=$(section "$1" | grep -c -F "$2")
	m=$(section "$1" | grep -c -F '[Veltro]')
	if [ "$n" -eq 1 ] && [ "$m" -eq 0 ]; then
		echo "PASS: $3"
	else
		echo "FAIL: $3: '$2' shown $n times, the marker $m times"
		section "$1"
		status=1
	fi
}
once CLI1 'Hello from the mock.' "veltro shows a one-line reply once"
once CLI2 'The file holds **one** word:' "veltro shows a reply of several lines once"
once CLI2 'nothing else' "veltro shows the end of a reply of several lines once"
once TEXT 'Hello from the mock.' "the session's text holds the reply once"

[ $status -eq 0 ] && echo "veltro_chatonly_test: PASS"
exit $status
