#!/usr/bin/env python3
#
# A fake CalDAV server for tests/host/caldavfs_test.sh: one calendar
# collection, shaped as Google's (/caldav/v2/<calendar id>/events/),
# over TLS, enough of RFC 4791 and RFC 6578 for caldavfs(4): PROPFIND
# (Depth 0 of the collection or of an object, Depth 1 of the
# collection), REPORT sync-collection and calendar-multiget, GET, PUT
# (If-Match honoured, 412 on a mismatch), DELETE (likewise).  Every
# request needs "Authorization: Bearer <--token>"; any other is 401.
#
# Two objects to begin with: standup (a daily event) and lunch.  The
# sync-token is the store's version; a token from no version it gave
# is refused with 403 and valid-sync-token, as RFC 6578 says.
#
# --touch FILE: when FILE appears holding an object's file name, that
# object is changed on the server (its summary and etag), once, as
# another client would; the test uses it for a sync and a conflict.
#
# It prints the port it listens on, then serves until killed.  Each
# request is a line in --log: method, path, depth, if-match, whether
# the bearer token was right, and for a REPORT which kind.
#
# usage: fake_caldav.py --cert C --key K --log F --token T [--touch FILE]

import argparse, os, re, ssl, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, quote

CAL = "test@example.com"
COLL = "/caldav/v2/" + quote(CAL, safe="") + "/events/"
LOCK = threading.Lock()
LOGF = None
TOKEN = None
TOUCH = None

def ics(uid, summary, start, end, rrule=None):
    r = "RRULE:%s\r\n" % rrule if rrule else ""
    return ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//fake//EN\r\n"
            "BEGIN:VEVENT\r\nUID:%s\r\nDTSTAMP:20260101T000000Z\r\n"
            "DTSTART:%s\r\nDTEND:%s\r\n%sSUMMARY:%s\r\nEND:VEVENT\r\n"
            "END:VCALENDAR\r\n") % (uid, start, end, r, summary)

# name -> (etag, data); version history: list of (version, name, gone)
STORE = {}
VERSION = 1
HISTORY = []
ETAGN = 100

def newetag():
    global ETAGN
    ETAGN += 1
    return '"e%d"' % ETAGN

def change(name, data):
    global VERSION
    VERSION += 1
    if data is None:
        STORE.pop(name, None)
    else:
        STORE[name] = (newetag(), data)
    HISTORY.append((VERSION, name, data is None))

def seed():
    today = time.strftime("%Y%m%d", time.gmtime())
    STORE["standup@example.com.ics"] = (newetag(),
        ics("standup@example.com", "Standup", today + "T000100Z", today + "T001500Z", "FREQ=DAILY"))
    STORE["lunch.ics"] = (newetag(),
        ics("lunch@example.com", "Lunch with Ada", "20260315T120000Z", "20260315T130000Z"))

def log(s):
    with open(LOGF, "a") as f:
        f.write(s + "\n")

def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

def href(name):
    return COLL + quote(name, safe="")	# '@' as %40, as Google sends it

def check_touch():
    if not TOUCH or not os.path.exists(TOUCH):
        return
    try:
        name = open(TOUCH).read().strip()
    except OSError:
        return
    os.rename(TOUCH, TOUCH + ".done")
    if name in STORE:
        _, data = STORE[name]
        change(name, data.replace("SUMMARY:", "SUMMARY:Moved: ", 1))
        log("touched " + name)

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n).decode("utf-8", "replace") if n else ""

    def send(self, code, body=b"", ctype="application/xml; charset=utf-8", extra=None):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def auth(self, method):
        good = self.headers.get("Authorization") == "Bearer " + TOKEN
        line = "%s %s depth=%s if-match=%s auth=%s" % (method, self.path,
            self.headers.get("Depth", "-"), self.headers.get("If-Match", "-"),
            "ok" if good else "bad")
        return good, line

    def name(self):
        p = unquote(self.path.split("?")[0])
        c = unquote(COLL)
        if p == c or p == c.rstrip("/"):
            return ""
        if p.startswith(c) and "/" not in p[len(c):]:
            return p[len(c):]
        return None

    def handle_one(self, method):
        with LOCK:
            check_touch()
            good, line = self.auth(method)
            b = self.body()
            if method == "REPORT":
                line += " kind=" + ("sync" if "sync-collection" in b else "multiget" if "calendar-multiget" in b else "?")
            if method == "PUT":
                line += " uid=" + (re.search(r"UID:([^\r\n]*)", b).group(1) if "UID:" in b else "-")
            log(line)
            if not good:
                return self.send(401, "", extra={"WWW-Authenticate": 'Bearer realm="fake"'})
            n = self.name()
            if n is None:
                return self.send(404)
            return getattr(self, "do_" + method.lower() + "_")(n, b)

    def ms(self, responses, token=None):
        t = "<d:sync-token>%s</d:sync-token>" % esc(token) if token else ""
        return self.send(207, '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<d:multistatus xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav" '
            'xmlns:cs="http://calendarserver.org/ns/">%s%s</d:multistatus>' % ("".join(responses), t))

    def member(self, name, data=False):
        etag, ics_ = STORE[name]
        cd = "<cal:calendar-data>%s</cal:calendar-data>" % esc(ics_) if data else ""
        return ("<d:response><d:href>%s</d:href><d:propstat><d:prop>"
                "<d:getetag>%s</d:getetag><d:resourcetype/>%s</d:prop>"
                "<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>") % (href(name), esc(etag), cd)

    def token(self):
        return "https://fake.example/sync/%d" % VERSION

    def do_propfind_(self, n, b):
        depth = self.headers.get("Depth", "1")
        if n == "":
            coll = ("<d:response><d:href>%s</d:href><d:propstat><d:prop>"
                    "<d:displayname>Test calendar</d:displayname>"
                    "<cs:getctag>c%d</cs:getctag><d:sync-token>%s</d:sync-token>"
                    "<d:resourcetype><d:collection/><cal:calendar/></d:resourcetype>"
                    "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>") % (COLL, VERSION, self.token())
            rs = [coll]
            if depth != "0":
                rs += [self.member(k) for k in sorted(STORE)]
            return self.ms(rs)
        if n not in STORE:
            return self.send(404)
        return self.ms([self.member(n)])

    def do_report_(self, n, b):
        if n != "":
            return self.send(400)
        if "sync-collection" in b:
            m = re.search(r"<[^>]*sync-token>([^<]*)<", b)
            tok = m.group(1).strip() if m else ""
            if tok == "":
                return self.ms([self.member(k) for k in sorted(STORE)], self.token())
            mm = re.match(r"https://fake\.example/sync/(\d+)$", tok)
            if not mm or int(mm.group(1)) > VERSION:
                return self.send(403, '<?xml version="1.0"?><d:error xmlns:d="DAV:"><d:valid-sync-token/></d:error>')
            since = int(mm.group(1))
            names = sorted({nm for v, nm, g in HISTORY if v > since})
            rs = []
            for nm in names:
                if nm in STORE:
                    rs.append(self.member(nm))
                else:
                    rs.append("<d:response><d:href>%s</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>" % href(nm))
            return self.ms(rs, self.token())
        if "calendar-multiget" in b:
            rs = []
            for h in re.findall(r"<[^>]*href>([^<]*)<", b):
                nm = unquote(h.rsplit("/", 1)[-1])
                if nm in STORE:
                    rs.append(self.member(nm, True))
                else:
                    rs.append("<d:response><d:href>%s</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>" % esc(h))
            return self.ms(rs)
        return self.send(400)

    def do_get_(self, n, b):
        if n not in STORE:
            return self.send(404)
        etag, data = STORE[n]
        return self.send(200, data, "text/calendar; charset=utf-8", {"ETag": etag})

    def do_put_(self, n, b):
        if n == "":
            return self.send(405)
        im = self.headers.get("If-Match")
        if im is not None and (n not in STORE or STORE[n][0] != im):
            return self.send(412)
        if "BEGIN:VCALENDAR" not in b:
            return self.send(400)
        created = n not in STORE
        change(n, b)
        return self.send(201 if created else 204)

    def do_delete_(self, n, b):
        if n not in STORE:
            return self.send(404)
        im = self.headers.get("If-Match")
        if im is not None and STORE[n][0] != im:
            return self.send(412)
        change(n, None)
        return self.send(204)

    def do_PROPFIND(self): self.handle_one("PROPFIND")
    def do_REPORT(self): self.handle_one("REPORT")
    def do_GET(self): self.handle_one("GET")
    def do_PUT(self): self.handle_one("PUT")
    def do_DELETE(self): self.handle_one("DELETE")

def main():
    global LOGF, TOKEN, TOUCH
    ap = argparse.ArgumentParser()
    ap.add_argument("--cert", required=True)
    ap.add_argument("--key", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--token", required=True)
    ap.add_argument("--touch")
    a = ap.parse_args()
    LOGF, TOKEN, TOUCH = a.log, a.token, a.touch
    open(LOGF, "w").close()
    seed()
    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(a.cert, a.key)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    print(srv.server_address[1], flush=True)
    srv.serve_forever()

if __name__ == "__main__":
    main()
