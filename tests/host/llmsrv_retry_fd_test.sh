#!/bin/sh
#
# llmsrv_retry_fd_test.sh — llmclient's own messages never reach a model's
# connection.
#
# llmclient took a copy of standard error when it was loaded
# (sys->fildes(2), a descriptor of its own number), and llmsrv's serve
# loop then made a new descriptor group keeping 1, 2 and its 9P
# connection: the copy's number was free again, and the next connection
# dialled took it.  Its "trying again" after a refused request was then
# written into the connection kept for the model service, and the
# service read it as the start of the next request (aiohttp: 400 Invalid
# method), so the retry failed.  Seen through claude-gate behind a
# keep-alive relay (tools/gate-bench/CAMPAIGN.md).
#
# A keep-alive server refuses every other request with a 503 (which
# llmclient tries again) and answers the rest; every request line it
# reads must be a request, and every ask answered.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
[ -f "$ROOT/dis/llmsrv.dis" ] || { echo "SKIP: dis/llmsrv.dis not built"; exit 77; }

WORK="$(mktemp -d)"
SERVER_PID=
EMU_PID=
SCRIPT=
cleanup() {
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
	[ -z "$SCRIPT" ] || rm -f "$SCRIPT"
	rm -rf "$WORK"
}
trap cleanup EXIT HUP INT TERM

cat > "$WORK/server.py" <<'PY'
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = sys.argv[1]
lock = threading.Lock()
posts = [0]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"       # connections kept, as aiohttp keeps them

    def parse_request(self):
        with open(LOG, "a") as f:
            f.write(json.dumps(self.raw_requestline.decode("latin-1")) + "\n")
        return super().parse_request()

    def do_GET(self):
        body = b'{"data": [{"id": "mock"}]}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", "0")))
        with lock:
            posts[0] += 1
            n = posts[0]
        if n % 2 == 1:
            self.send_response(503)
            self.send_header("Retry-After", "1")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        events = [
            {"choices": [{"delta": {"content": "answer %d" % n}, "finish_reason": None}]},
            {"choices": [{"delta": {}, "finish_reason": "stop"}],
             "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}},
        ]
        body = ("".join("data: " + json.dumps(e) + "\n\n" for e in events)
                + "data: [DONE]\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
PY

python3 "$WORK/server.py" "$WORK/lines" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
# a cold Python on a loaded macOS runner took more than five seconds
while [ ! -s "$WORK/port" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: server did not start"; cat "$WORK/server.log"; exit 1; }
PORT=$(cat "$WORK/port")

SCRIPT="$ROOT/tests/inferno/.llmsrv-retry-fd.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
id=\`{cat /mnt/llm/new}
for i in 1 2 3 4 5 6 {
	echo request-\$i > /mnt/llm/\$id/ask
	echo ASK \$i \`{cat /mnt/llm/\$id/ask}
}
echo RETRY_FD_DONE
EOF
chmod +x "$SCRIPT"

: > "$WORK/emu.log"
OPENAI_API_KEY=test "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" \
	> "$WORK/emu.log" 2>&1 </dev/null &
EMU_PID=$!
i=0
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 120 ]; do
	grep -q '^RETRY_FD_DONE$' "$WORK/emu.log" && break
	sleep 0.5; i=$((i + 1))
done
kill -9 "$EMU_PID" 2>/dev/null || true
EMU_PID=

FAILED=0
grep -q '^RETRY_FD_DONE$' "$WORK/emu.log" || { echo "FAIL: the asks did not finish"; FAILED=1; }
n=$(grep -c '^ASK [0-9] answer [0-9]' "$WORK/emu.log" || true)
[ "$n" -eq 6 ] && echo "PASS: six asks, each refused once and answered on the retry" ||
	{ echo "FAIL: $n of 6 asks answered"; FAILED=1; }
bad=$(grep -v '^"\(GET\|POST\) /' "$WORK/lines" || true)
if [ -z "$bad" ]; then
	echo "PASS: every line the server read began a request ($(wc -l < "$WORK/lines") lines)"
else
	echo "FAIL: the server read what was not a request:"; echo "$bad" | head -5; FAILED=1
fi
[ "$FAILED" -eq 0 ] || { echo "--- emu"; tail -30 "$WORK/emu.log"; exit 1; }
echo "llmsrv_retry_fd_test: all passed"
