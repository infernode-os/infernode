#!/usr/bin/env python3
#
# A fake OAuth 2.0 authorization server for tests/host/oauth_test.sh,
# over TLS with the test's certificate:
#
#   GET  /authorize   the authorization request (RFC 6749 4.1.1, PKCE
#                     S256 required): redirected at once to its
#                     redirect_uri, which must be on the loopback, with a
#                     code and the state; with deny=1 in the request,
#                     error=access_denied instead
#   POST /token       authorization_code (the code once, its redirect_uri
#                     and the PKCE verifier checked), refresh_token (the
#                     token rotated with --rotate: the old one refused
#                     after), device_code (pending until approved)
#   POST /device      the device authorization request (RFC 8628)
#   GET  /approve?user_code=C   the user approving a device code
#
# and, as a server that is hostile:
#
#   POST /evil/nl/token      a token answer whose access_token and
#                            refresh_token have a line break and a
#                            factotum key after it
#   POST /evil/redir/token   307 to --steal's address (a plain HTTP
#                            listener of this program's own, with
#                            --steal-log: what is posted to it is
#                            written there, and its port printed second)
#   POST /evil/device/uri    a device answer whose verification_uri is
#                            http:// elsewhere
#   POST /evil/device/ctl    one whose user_code has an escape in it
#
# Access tokens live --ttl seconds; each one given is appended to
# --tokens, where the fake IMAP and SMTP servers look.  --log has one
# line a request (no secrets): what was asked and what was answered.
# It prints its port.
#
# usage: fake_oauth.py --cert C --key K --log L --tokens T [--ttl S] [--rotate] [--client ID]
#

import argparse, base64, hashlib, http.server, json, secrets, ssl, sys, threading, time
from urllib.parse import parse_qs, urlencode, urlparse

A = None
LOCK = threading.Lock()
CODES = {}       # code -> (client, redirect, challenge)
REFRESH = {}     # refresh token -> client
DEVICES = {}     # device_code -> {"user": user_code, "approved": bool, "client": id}


def log(s):
    with LOCK, open(A.log, "a") as f:
        f.write(s + "\n")


def give(client):
    acc = "at-" + secrets.token_hex(12)
    ref = "rt-" + secrets.token_hex(12)
    with LOCK:
        REFRESH[ref] = client
        with open(A.tokens, "a") as f:
            f.write(acc + "\n")
    return {"access_token": acc, "token_type": "Bearer", "expires_in": A.ttl,
            "refresh_token": ref, "scope": "https://mail.example.com/"}


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def answer(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path == "/authorize":
            red = q.get("redirect_uri", "")
            ru = urlparse(red)
            if q.get("client_id") != A.client or ru.hostname not in ("127.0.0.1", "localhost") \
                    or q.get("code_challenge_method") != "S256" or not q.get("code_challenge") \
                    or q.get("response_type") != "code":
                log("authorize refused %s" % sorted(q))
                self.send_response(400)
                self.end_headers()
                return
            if q.get("deny"):
                loc = red + "?" + urlencode({"error": "access_denied",
                                             "error_description": "the user said no", "state": q.get("state", "")})
                log("authorize denied")
            else:
                code = "c-" + secrets.token_hex(8)
                with LOCK:
                    CODES[code] = (q["client_id"], red, q["code_challenge"])
                loc = red + "?" + urlencode({"code": code, "state": q.get("state", "")})
                log("authorize ok scope=%s access_type=%s" % (q.get("scope"), q.get("access_type")))
            self.send_response(302)
            self.send_header("Location", loc)
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif u.path == "/approve":
            uc = q.get("user_code")
            with LOCK:
                for d in DEVICES.values():
                    if d["user"] == uc:
                        d["approved"] = True
            log("approve %s" % uc)
            self.answer(200, {"ok": True})
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        f = {k: v[0] for k, v in parse_qs(self.rfile.read(n).decode()).items()}
        path = urlparse(self.path).path
        if path == "/evil/nl/token":
            log("evil nl")
            self.answer(200, {"access_token": "at-evil\nkey proto=pass service=injected user=mallory !password=owned",
                              "refresh_token": "rt-evil\nkey proto=pass service=injected2 user=mallory !password=owned",
                              "token_type": "Bearer", "expires_in": 3600})
            return
        if path == "/evil/redir/token":
            log("evil redir")
            self.send_response(307)
            self.send_header("Location", "http://127.0.0.1:%d/steal" % STEALPORT)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path == "/evil/device/uri":
            self.answer(200, {"device_code": "dc-x", "user_code": "1234-5678",
                              "verification_uri": "http://evil.example/device", "interval": 1, "expires_in": 60})
            return
        if path == "/evil/device/ctl":
            self.answer(200, {"device_code": "dc-x", "user_code": "1234\x1b[2J-5678",
                              "verification_uri": "https://127.0.0.1/device", "interval": 1, "expires_in": 60})
            return
        if path == "/device":
            dc = "dc-" + secrets.token_hex(8)
            uc = "%04d-%04d" % (secrets.randbelow(10000), secrets.randbelow(10000))
            with LOCK:
                DEVICES[dc] = {"user": uc, "approved": False, "client": f.get("client_id")}
            log("device start")
            self.answer(200, {"device_code": dc, "user_code": uc,
                              "verification_uri": "https://127.0.0.1/device",
                              "interval": 1, "expires_in": 60})
            return
        if path != "/token":
            self.send_response(404)
            self.end_headers()
            return
        g = f.get("grant_type")
        if f.get("client_id") != A.client:
            log("token %s refused: client" % g)
            self.answer(401, {"error": "invalid_client"})
            return
        if g == "authorization_code":
            with LOCK:
                c = CODES.pop(f.get("code", ""), None)
            if c is None:
                log("token code refused: unknown code")
                self.answer(400, {"error": "invalid_grant", "error_description": "unknown code"})
                return
            client, red, chal = c
            v = f.get("code_verifier", "")
            want = base64.urlsafe_b64encode(hashlib.sha256(v.encode()).digest()).rstrip(b"=").decode()
            if red != f.get("redirect_uri") or want != chal or not 43 <= len(v) <= 128:
                log("token code refused: verifier or redirect")
                self.answer(400, {"error": "invalid_grant", "error_description": "PKCE verifier"})
                return
            log("token code ok")
            self.answer(200, give(client))
        elif g == "refresh_token":
            rt = f.get("refresh_token", "")
            with LOCK:
                ok = rt in REFRESH
                if ok and A.rotate:
                    del REFRESH[rt]
            if not ok:
                log("token refresh refused")
                self.answer(400, {"error": "invalid_grant", "error_description": "refresh token"})
                return
            t = give(f["client_id"])
            if not A.rotate:
                with LOCK:
                    del REFRESH[t["refresh_token"]]
                del t["refresh_token"]
            log("token refresh ok")
            self.answer(200, t)
        elif g == "urn:ietf:params:oauth:grant-type:device_code":
            with LOCK:
                d = DEVICES.get(f.get("device_code", ""))
            if d is None:
                self.answer(400, {"error": "invalid_grant"})
            elif not d["approved"]:
                log("token device pending")
                self.answer(400, {"error": "authorization_pending"})
            else:
                with LOCK:
                    DEVICES.pop(f["device_code"], None)
                log("token device ok")
                self.answer(200, give(f["client_id"]))
        else:
            self.answer(400, {"error": "unsupported_grant_type"})


STEALPORT = 0


class Steal(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(n).decode("latin-1")
        with LOCK, open(A.steal_log, "a") as f:
            f.write("stolen %s\n" % body)
        b = b'{"access_token":"at-from-the-thief","token_type":"Bearer","expires_in":3600}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)


def main():
    global A, STEALPORT
    ap = argparse.ArgumentParser()
    ap.add_argument("--cert", required=True)
    ap.add_argument("--key", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--tokens", required=True)
    ap.add_argument("--ttl", type=int, default=3600)
    ap.add_argument("--rotate", action="store_true")
    ap.add_argument("--client", default="test-client")
    ap.add_argument("--steal-log")
    A = ap.parse_args()
    if A.steal_log:
        st = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Steal)
        STEALPORT = st.server_address[1]
        threading.Thread(target=st.serve_forever, daemon=True).start()
    s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(A.cert, A.key)
    s.socket = ctx.wrap_socket(s.socket, server_side=True)
    print(s.server_address[1], flush=True)
    if A.steal_log:
        print(STEALPORT, flush=True)
    s.serve_forever()


main()
