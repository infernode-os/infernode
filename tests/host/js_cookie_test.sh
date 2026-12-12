#!/bin/sh
#
# js_cookie_test.sh — document.cookie on a page fetched through webfs
# (lib/js/dom.js, N.cookies in appl/lib/js/jsdom.b): the cookies the
# server set that a script of this page may see, by RFC 6265's rules,
# longest path first: not an HttpOnly one, not a Secure one on an http
# page, not an expired one, not one for another path; a cookie the
# script sets is in the jar and read back, and sent with the next
# request; one it sets with max-age=0 is gone at once (it was read back
# for the rest of that second).  The choosing is the host's: every read of document.cookie
# had parsed the page's URL and filtered the whole jar in JavaScript,
# which was a quarter to a half of a news page's script time; now the
# jar is read again only when its file's version changes, so the test
# has a response set a cookie after the page has read its own, and a
# cookie run out between two reads.  Cookies a script sets are written
# to the jar when its task is done, and read back before that from the
# text in hand: one set twice is there once, a Secure one set on an http
# page not at all.  A
# loopback server sets the cookies.  Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "js_cookie_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "js_cookie_test: SKIP (no python3)"; exit 77; }
[ -f dis/tests/js/jspage.dis ] || { echo "js_cookie_test: SKIP (tests not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/jscookie.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d" "$ROOT/tmp/js_cookie_test.sh"' EXIT
cat >"$d/serve.py" <<'PY'
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a):
        pass
    def reply(self, body, cookies=()):
        b = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(b)))
        for c in cookies:
            self.send_header("Set-Cookie", c)
        self.end_headers()
        self.wfile.write(b)
    def do_GET(self):
        if self.path == "/a/b/page":
            return self.reply("""<!doctype html><title>start</title>
<script>
var before = document.cookie;
document.cookie = 'js=8';
document.cookie = 'js=9';
document.cookie = 's2=1; secure';
document.cookie = 'gone=1; max-age=0';
document.cookie = 'far=2; path=/elsewhere';
document.title = before + ' | ' + document.cookie + ' | ' + document.domain;
</script>""", [
                "plain=1",
                "root=2; Path=/",
                "deep=3; Path=/a/b",
                "other=4; Path=/x",
                "ho=5; HttpOnly",
                "sec=6; Secure",
                "old=7; Max-Age=0",
                "past=8; Expires=Thu, 01 Jan 1970 00:00:01 GMT",
                "top=10; Path=/a",
            ])
        if self.path == "/a/b/later":
            return self.reply("""<!doctype html><title>start</title>
<script>
document.cookie = 'short=1; max-age=1';
var a = document.cookie;
fetch('/a/b/set').then(function () {
	var b = document.cookie;
	setTimeout(function () { document.title = a + ' | ' + b + ' | ' + document.cookie; }, 2600);
});
</script>""")
        if self.path == "/a/b/set":
            return self.reply("ok", ["late=1; Path=/", "ho2=1; HttpOnly"])
        if self.path == "/a/b/next":
            return self.reply("<!doctype html><title>sent %s</title>" % self.headers.get("Cookie", ""))
        self.send_error(404)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
python3 "$d/serve.py" >"$d/port" &
srv=$!
i=0
while [ ! -s "$d/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
port=$(cat "$d/port")
[ -n "$port" ] || { echo "FAIL: the server did not start"; exit 1; }
u="http://127.0.0.1:$port"

mkdir -p "$ROOT/tmp"
cat >"$ROOT/tmp/js_cookie_test.sh" <<SH
load std
bind -a '#I' /net
ndb/cs
webfs
echo R_PAGE
/dis/tests/js/jspage.dis -k -w 1500 $u/a/b/page
echo R_NEXT
/dis/tests/js/jspage.dis -k -w 1500 $u/a/b/next
echo R_LATER
/dis/tests/js/jspage.dis -k -w 4500 $u/a/b/later
echo R_END
SH
out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
	"sh /tmp/js_cookie_test.sh; echo halt > '#c/sysctl'" 2>&1)

failed=0
check() {
	got=$(echo "$out" | sed -n "/^R_$1/,/^R_/p" | sed -n 's/^title: //p' | tail -1)
	if [ "$got" = "$2" ]; then
		echo "PASS: $3"
	else
		echo "FAIL: $3: title '$got', want '$2'"
		failed=1
	fi
}
check PAGE 'deep=3; plain=1; top=10; root=2 | deep=3; plain=1; js=9; top=10; root=2 | 127.0.0.1' "document.cookie has the page's cookies, longest path first, and a script's own"
check NEXT 'sent top=10; ho=5; deep=3; root=2; plain=1; js=9' "a cookie a script set is sent with the next request"
check LATER 'deep=3; plain=1; js=9; short=1; top=10; root=2 | deep=3; plain=1; js=9; short=1; top=10; root=2; late=1 | deep=3; plain=1; js=9; top=10; root=2; late=1' "a cookie a later response set is seen at the next read, and one that has run out is gone"
[ $failed = 0 ] && { echo "ALL PASS"; exit 0; }
echo "$out" | tail -20 | sed 's/^/    /'
exit 1
