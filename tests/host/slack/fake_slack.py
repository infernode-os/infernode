#!/usr/bin/env python3
"""A fake Slack for tests/host/slack9p_test.sh, standard library only:
the Web API methods slack9p calls and Socket Mode's WebSocket, over TLS
with the test's certificate.

  POST /api/<method>   auth.test, users.list, users.conversations,
                       conversations.history, chat.postMessage (user
                       token xoxp-test), apps.connections.open (app
                       token xapp-test); another token is invalid_auth
  GET  /link           Socket Mode: hello, then an events_api envelope
                       for each message posted (as Slack echoes a user's
                       own), each of which must be acknowledged

A post's text decides what comes back over the socket:
  "!from bob TEXT"   a message from bob with TEXT in its place
  "!disconnect"      Socket Mode's disconnect, after which the client
                     opens a connection again
  "!chan ID TEXT"    a message TEXT in a conversation with that id,
                     whatever it is
  "!flood N"         N messages, each in a conversation of its own
                     (F00001 ...)
  "!long N"          a message of N two-byte letters and " END"
  "!raw TEXT"        a message TEXT with Slack's own < and > in it
  "!slowhist"        the next history is answered after three seconds
  "slow ..."         the message itself, the post answered after three
  anything else      the message itself

An app token xapp-mute has a first socket that says hello and then
nothing, and reads nothing, as one whose network has gone; the next one
is as xapp-test's.  An app token xapp-plain is answered with a ws:// address for Socket
Mode, a plain listener that logs "plain socket" for a connection.

--log has a line a request (never a token): the method and what it was
given; "ack ID" for each acknowledgement, "socket open" for each socket.
Prints the port.
"""

import argparse, base64, hashlib, html, http.server, json, socket, ssl, struct, threading, time
from urllib.parse import parse_qs

GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
A = None
LOCK = threading.Lock()
SOCKS = []
ENV = [0]
SLOW = {}
TS = [1700000000]

USERS = [{"id": "U1", "name": "alice"}, {"id": "U2", "name": "bob"}]
CONVS = [
    {"id": "C1", "name": "general", "is_channel": True, "num_members": 2,
     "topic": {"value": "Everything"}, "purpose": {"value": "Talk"}},
    {"id": "C2", "name": "ops", "is_channel": True, "num_members": 1,
     "topic": {"value": ""}, "purpose": {"value": ""}},
    {"id": "D1", "is_im": True, "user": "U2"},
]
HISTORY = {
    "C1": [  # newest first, as Slack gives them
        {"ts": "1690000002.000200", "user": "U2", "text": "see <#C2|ops> &amp; <https://example.org|the page>"},
        {"ts": "1690000001.000100", "user": "U1", "text": "hello <@U2>\nsecond line"},
    ],
    "C2": [], "D1": [{"ts": "1690000003.000300", "user": "U2", "text": "psst"}],
}


def log(s):
    with LOCK, open(A.log, "a") as f:
        f.write(s + "\n")


def frame(op, data):
    n = len(data)
    if n < 126:
        h = bytes([0x80 | op, n])
    elif n < 65536:
        h = bytes([0x80 | op, 126]) + struct.pack(">H", n)
    else:
        h = bytes([0x80 | op, 127]) + struct.pack(">Q", n)
    return h + data


def recvn(f, n):
    b = f.read(n)
    if len(b) < n:
        raise EOFError
    return b


def readframe(f):
    b0, b1 = recvn(f, 2)
    op, n = b0 & 0xF, b1 & 0x7F
    if n == 126:
        n = struct.unpack(">H", recvn(f, 2))[0]
    elif n == 127:
        n = struct.unpack(">Q", recvn(f, 8))[0]
    mask = recvn(f, 4) if b1 & 0x80 else b"\0\0\0\0"
    d = bytes(x ^ mask[i % 4] for i, x in enumerate(recvn(f, n)))
    return op, d


def push(obj):
    with LOCK:
        socks = list(SOCKS)
    for s in socks:
        try:
            s.sendall(frame(1, json.dumps(obj).encode()))
        except OSError:
            pass


def event(channel, user, text):
    with LOCK:
        ENV[0] += 1
        TS[0] += 1
        env, ts = "env-%d" % ENV[0], "%d.000100" % TS[0]
    push({"envelope_id": env, "type": "events_api", "accepts_response_payload": False,
          "payload": {"event": {"type": "message", "channel": channel, "user": user,
                                "text": text, "ts": ts}}})
    return ts


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def answer(self, obj, code=200):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        f = {k: v[0] for k, v in parse_qs(self.rfile.read(n).decode()).items()}
        method = self.path.rsplit("/", 1)[-1]
        tok = self.headers.get("Authorization", "")
        want = "Bearer xapp-test" if method == "apps.connections.open" else "Bearer xoxp-test"
        if method == "apps.connections.open" and tok == "Bearer xapp-plain":
            log("apps.connections.open plain")
            self.answer({"ok": True, "url": "ws://127.0.0.1:%d/link" % A.plainport})
            return
        if method == "apps.connections.open" and tok == "Bearer xapp-mute":
            log("apps.connections.open mute")
            self.answer({"ok": True, "url": "wss://127.0.0.1:%d/%s" % (A.port, "link" if SLOW.get("muted") else "mute")})
            SLOW["muted"] = True
            return
        if tok != want:
            log("%s invalid_auth" % method)
            self.answer({"ok": False, "error": "invalid_auth"})
            return
        if method == "auth.test":
            log("auth.test")
            self.answer({"ok": True, "url": "https://test.slack.com/", "team": "Test Team",
                         "user": "alice", "team_id": "T1", "user_id": "U1"})
        elif method == "users.list":
            log("users.list")
            self.answer({"ok": True, "members": USERS, "response_metadata": {"next_cursor": ""}})
        elif method == "users.conversations":
            log("users.conversations types=%s" % f.get("types"))
            self.answer({"ok": True, "channels": CONVS, "response_metadata": {"next_cursor": ""}})
        elif method == "conversations.history":
            log("conversations.history %s" % f.get("channel"))
            if SLOW.pop("hist", None):
                time.sleep(3)
            self.answer({"ok": True, "messages": HISTORY.get(f.get("channel"), [])})
        elif method == "chat.postMessage":
            ch, text = f.get("channel"), f.get("text", "")
            log("post %s %s" % (ch, text.replace("\n", "\\n")))
            if text == "!slowhist":
                SLOW["hist"] = True
            elif text.startswith("!raw "):
                event(ch, "U2", html.unescape(text[5:]))
            elif text == "!disconnect":
                push({"type": "disconnect", "reason": "refresh_requested"})
            elif text.startswith("!chan "):
                w = text.split(" ", 2)
                event(w[1].replace("\\n", "\n"), "U1", w[2] if len(w) > 2 else "")
            elif text.startswith("!flood "):
                for i in range(int(text.split()[1])):
                    event("F%05d" % i, "U1", "flood")
            elif text.startswith("!long "):
                event(ch, "U1", "\u00e9" * int(text.split()[1]) + " END")
            elif text.startswith("!from bob "):
                event(ch, "U2", text[len("!from bob "):])
            else:
                event(ch, "U1", text)
            if text.startswith("slow "):
                time.sleep(3)
            self.answer({"ok": True, "channel": ch, "ts": "%d.000100" % TS[0]})
        elif method == "apps.connections.open":
            log("apps.connections.open")
            self.answer({"ok": True, "url": "wss://127.0.0.1:%d/link" % A.port})
        else:
            self.answer({"ok": False, "error": "unknown_method"})

    def do_GET(self):
        if self.path not in ("/link", "/mute") or self.headers.get("Upgrade", "").lower() != "websocket":
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        acc = base64.b64encode(hashlib.sha1(self.headers["Sec-WebSocket-Key"].encode() + GUID).digest())
        self.wfile.write(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                         b"Connection: Upgrade\r\nSec-WebSocket-Accept: " + acc + b"\r\n\r\n")
        self.wfile.flush()
        s = self.connection
        log("socket open")
        s.sendall(frame(1, json.dumps({"type": "hello", "num_connections": 1}).encode()))
        if self.path == "/mute":
            time.sleep(600)
        with LOCK:
            SOCKS.append(s)
        try:
            while True:
                op, d = readframe(self.rfile)
                if op == 8:
                    s.sendall(frame(8, d[:2]))
                    break
                if op == 9:
                    s.sendall(frame(10, d))
                elif op == 1:
                    try:
                        m = json.loads(d)
                        log("ack %s" % m.get("envelope_id"))
                    except ValueError:
                        log("bad frame")
        except (EOFError, OSError, ValueError):
            pass
        finally:
            with LOCK:
                if s in SOCKS:
                    SOCKS.remove(s)
            log("socket closed")
        self.close_connection = True


def plain(pl):
    while True:
        c, _ = pl.accept()
        log("plain socket")
        c.close()


def main():
    global A
    ap = argparse.ArgumentParser()
    ap.add_argument("--cert", required=True)
    ap.add_argument("--key", required=True)
    ap.add_argument("--log", required=True)
    A = ap.parse_args()
    s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(A.cert, A.key)
    s.socket = ctx.wrap_socket(s.socket, server_side=True)
    A.port = s.server_address[1]
    pl = socket.socket()
    pl.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    pl.bind(("127.0.0.1", 0))
    pl.listen(8)
    A.plainport = pl.getsockname()[1]
    threading.Thread(target=plain, args=(pl,), daemon=True).start()
    print(A.port, flush=True)
    s.serve_forever()


main()
