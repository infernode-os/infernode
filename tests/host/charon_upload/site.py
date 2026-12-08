#!/usr/bin/env python3
"""A page with a file input for charon_upload_test.sh; a POST's parts
are saved under the directory given, each as its field's name, with
the part's filename and Content-Type in NAME.meta."""
import email.parser, email.policy, http.server, os, sys

port, out = int(sys.argv[1]), sys.argv[2]

PAGE = b"""<!doctype html><html><head><title>upload</title></head><body>
<form method=post action=/post enctype=multipart/form-data>
<input name=caption> <input type=file name=doc> <input type=submit value=Send>
</form></body></html>"""

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, body, status=200):
        self.send_response(status)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        self.send(PAGE)
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(n)
        msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
            b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + body)
        for part in msg.iter_parts():
            name = part.get_param("name", header="content-disposition")
            data = part.get_payload(decode=True) or b""
            with open(os.path.join(out, name), "wb") as f:
                f.write(data)
            with open(os.path.join(out, name + ".meta"), "w") as f:
                f.write("%s %s\n" % (part.get_filename(), part.get_content_type()))
        self.send(b"<!doctype html><title>sent</title><p>sent</p>")

http.server.ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
