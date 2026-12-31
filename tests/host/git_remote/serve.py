#
# serve.py ROOT EMU -- git_remote_test.sh's server, driver and checks
#

import gzip
import http.server
import os
import shutil
import subprocess
import sys
import tempfile
import threading

ROOT, EMU = sys.argv[1:3]
ROOT = os.path.abspath(ROOT)	# "." as CI gives it
TMP = tempfile.mkdtemp(prefix="gitremote", dir=os.path.join(ROOT, "tmp"))
INF = TMP[len(ROOT):]		# as the emulator names it
ENV = {
	"PATH": os.environ["PATH"], "HOME": TMP, "GIT_CONFIG_NOSYSTEM": "1",
	"GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
	"GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com",
}
status = 0


def git(d, *a, ok=True):
	x = subprocess.run(["git", "-C", os.path.join(TMP, d)] + list(a), env=ENV, capture_output=True, text=True)
	if ok and x.returncode:
		raise SystemExit("host git %s: %s" % (" ".join(a), x.stderr))
	return x.stdout.strip() if ok else x


def check(what, good, more=""):
	global status
	print(("PASS: " if good else "FAIL: ") + what)
	if not good:
		status = 1
		if more:
			print("    " + str(more)[-1500:].replace("\n", "\n    "))


class Srv(http.server.BaseHTTPRequestHandler):
	protocol_version = "HTTP/1.1"

	def log_message(self, *a):
		pass

	def answer(self, typ, body, code=200):
		self.send_response(code)
		self.send_header("Content-Type", typ)
		self.send_header("Content-Length", str(len(body)))
		self.end_headers()
		self.wfile.write(body)

	def run(self, repo, svc, *a, data=b""):
		if svc == "receive-pack" and "Authorization" not in self.headers:
			self.answer("text/plain", b"who are you?\n", 401)
			return None
		return subprocess.run(["git", svc, "--stateless-rpc"] + list(a) + [os.path.join(TMP, repo)],
			env=ENV, input=data, capture_output=True).stdout

	def do_GET(self):
		path, _, q = self.path.partition("?")
		repo = path.strip("/").split("/")[0]
		svc = q.replace("service=git-", "")
		if not path.endswith("/info/refs") or svc not in ("upload-pack", "receive-pack"):
			return self.answer("text/plain", b"no\n", 404)
		# as many servers do, the refs are told to anyone
		out = subprocess.run(["git", svc, "--stateless-rpc", "--advertise-refs", os.path.join(TMP, repo)],
			env=ENV, capture_output=True).stdout
		l = b"# service=git-%s\n" % svc.encode()
		self.answer("application/x-git-%s-advertisement" % svc, b"%04x%s0000" % (len(l) + 4, l) + out)

	def do_POST(self):
		repo, svc = self.path.strip("/").split("/")[:2]
		data = self.rfile.read(int(self.headers["Content-Length"]))
		if self.headers.get("Content-Encoding") == "gzip":
			data = gzip.decompress(data)
		out = self.run(repo, svc.replace("git-", ""), data=data)
		if out is not None:
			self.answer("application/x-%s-result" % svc, out)


def inferno(*cmds):
	"""each command in turn; [(ok, output)]"""
	s = "load std\nbind -a '#I' /net >[2] /dev/null\nndb/cs\ncd %s\n" % INF
	for i, c in enumerate(cmds):
		s += "echo '=== %d'\nif {%s >[2=1]} {echo '=== ok'} {echo '=== no'}\n" % (i, c)
	s += "echo '=== end'\necho halt > /dev/sysctl\n"
	with open(os.path.join(TMP, "script"), "w") as f:
		f.write(s)
	try:
		out = subprocess.run([EMU, "-c1", "-r" + ROOT, "/dis/sh.dis", INF + "/script"],
			stdin=subprocess.DEVNULL, capture_output=True, timeout=90).stdout.decode("utf-8", "replace")
	except subprocess.TimeoutExpired as e:
		out = (e.stdout or b"").decode("utf-8", "replace") + "\n(did not finish)"
	r = []
	for i in range(len(cmds)):
		_, _, x = out.partition("=== %d\n" % i)
		x = x.partition("\n=== %d\n" % (i + 1))[0] if i + 1 < len(cmds) else x.partition("\n=== end")[0]
		r.append((x.endswith("=== ok"), x))
	return r


def tree(d):
	fs = {}
	for b, ds, ns in os.walk(os.path.join(TMP, d)):
		if ".git" in ds:
			ds.remove(".git")
		for n in ns:
			p = os.path.join(b, n)
			with open(p, "rb") as f:
				fs[os.path.relpath(p, os.path.join(TMP, d))] = f.read()
	return fs


def write(d, n, s):
	p = os.path.join(TMP, d, n)
	os.makedirs(os.path.dirname(p), exist_ok=True)
	with open(p, "w") as f:
		f.write(s)


def commit(d, m):
	git(d, "add", "-A")
	git(d, "commit", "-qm", m)


def fsck(d):
	x = git(d, "fsck", "--strict", "--full", ok=False)
	return x.returncode == 0, x.stdout + x.stderr


def main():
	for d in ("up.git", "empty.git"):
		os.mkdir(os.path.join(TMP, d))
		git(d, "init", "-q", "--bare", "-b", "main")
		git(d, "config", "http.receivepack", "true")
	os.mkdir(os.path.join(TMP, "w"))
	git("w", "init", "-q", "-b", "main")
	git("w", "remote", "add", "origin", os.path.join(TMP, "up.git"))
	lines = ["line %d of a file that grows and changes" % i for i in range(400)]
	for i in range(60):
		lines[i * 5] = "changed in commit %d" % i
		lines.append("added in commit %d" % i)
		write("w", "big.txt", "\n".join(lines))
		write("w", "d/f%d.txt" % (i % 9), "%d\n" % i)
		if i == 20:
			write("w", "a name/with blanks é", "x\n")
			write("w", "empty", "")
			git("w", "branch", "topic/one") if git("w", "rev-list", "--all", "--count") != "0" else None
		commit("w", "commit %d" % i)
		if i == 30:
			git("w", "tag", "-a", "-m", "a tag", "v1")
			git("w", "tag", "light")
	git("w", "push", "-q", "origin", "--all")
	git("w", "push", "-q", "origin", "--tags")
	git("up.git", "repack", "-adfq", "--depth=50")

	srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Srv)
	threading.Thread(target=srv.serve_forever, daemon=True).start()
	url = "http://127.0.0.1:%d/" % srv.server_port

	(r, again) = inferno("cmd/git/clone %sup.git c" % url, "cmd/git/clone %sempty.git c" % url)
	check("clone", r[0], r[1])
	if not r[0]:
		return
	ok, why = fsck("c")
	check("the clone is sound to git fsck --strict", ok, why)
	check("its work tree is the server's", tree("c") == tree("w"))
	check("its HEAD is the server's", git("c", "rev-parse", "HEAD") == git("up.git", "rev-parse", "main"))
	check("it has the server's branches", git("c", "rev-parse", "refs/remotes/origin/topic/one") == git("up.git", "rev-parse", "topic/one"))
	check("it has the server's tags", [git("c", "rev-parse", t) for t in ("v1", "light", "v1^{commit}")] ==
		[git("up.git", "rev-parse", t) for t in ("v1", "light", "v1^{commit}")])
	check("a clone over a repository is refused, that one as it was", not again[0] and tree("c") == tree("w"), again[1])

	write("c", ".git/credentials", "user:token\n")
	git("w", "rm", "-q", "d/f3.txt")
	write("w", "new/one.txt", "new\n")
	commit("w", "from there")
	(r0, ) = inferno("@{pctl forkns; cd c; cmd/git/fetch}")
	check("a fetch with nothing new", r0[0], r0[1])
	git("w", "push", "-q", "origin", "main")
	(r, log, st) = inferno("@{pctl forkns; cd c; cmd/git/pull}", "cmd/git/log.sh -n 1 c", "cmd/git/status.sh c")
	check("pull", r[0], r[1])
	check("the work tree is the server's again, the file removed there gone", tree("c") == tree("w"),
		sorted(set(tree("c")) ^ set(tree("w"))))
	check("log has the commit pulled", "from there" in log[1], log[1])
	check("status has nothing to say", st[1].strip() == "=== ok", st[1])

	# one branch, as most have: the clone's own and origin's are at the
	# one commit, and git says ACK for each
	os.mkdir(os.path.join(TMP, "one.git"))
	git("one.git", "init", "-q", "--bare", "-b", "main")
	git("w", "push", "-q", os.path.join(TMP, "one.git"), "main~5:refs/heads/main")
	(r, ) = inferno("cmd/git/clone %sone.git one" % url)
	git("w", "push", "-q", os.path.join(TMP, "one.git"), "main")
	(p, ) = inferno("@{pctl forkns; cd one; cmd/git/pull}")
	check("a pull into a clone of one branch", r[0] and p[0] and tree("one") == tree("w"), p[1])

	write("c", "mine é.txt", "mine\n")
	(a, c, p, same) = inferno("cmd/git/add c", "cmd/git/commit -m 'from here' c", "@{pctl forkns; cd c; cmd/git/push}", "@{pctl forkns; cd c; cmd/git/push}")
	check("add, commit and push", a[0] and c[0] and p[0], a[1] + c[1] + p[1])
	check("the server's branch is the commit pushed", git("up.git", "rev-parse", "main") == git("c", "rev-parse", "HEAD"))
	check("a push again has nothing to send", same[0] and "up-to-date" in same[1], same[1])
	for d in ("up.git", "c"):
		ok, why = fsck(d)
		check("%s is sound" % ("the server's repository" if d == "up.git" else "the clone"), ok, why)

	git("w", "pull", "-q", "--ff-only", "origin", "main")
	check("the host's git has the file pushed", tree("w") == tree("c"))
	write("w", "theirs.txt", "theirs\n")
	commit("w", "theirs")
	git("w", "push", "-q", "origin", "main")
	write("c", "ours.txt", "ours\n")
	was, mine = git("up.git", "rev-parse", "main"), tree("c")
	(a, c, p, f, m) = inferno("cmd/git/add c", "cmd/git/commit -m ours c", "@{pctl forkns; cd c; cmd/git/push}", "@{pctl forkns; cd c; cmd/git/fetch}", "cmd/git/merge c main")
	check("a push that would lose the server's commits is refused", a[0] and c[0] and not p[0] and git("up.git", "rev-parse", "main") == was, p[1])
	(p, ) = inferno("@{pctl forkns; cd c; cmd/git/pull}")
	check("a pull that is no fast-forward is refused, the files as they were", not p[0] and tree("c") == mine, p[1])

	(r, ) = inferno("cmd/git/clone %sempty.git e" % url)
	check("clone of an empty repository", r[0], r[1])
	if r[0]:
		write("e", "first.txt", "first\n")
		write("e", ".git/credentials", "user:token\n")
		(a, c, p) = inferno("cmd/git/add e", "cmd/git/commit -m first e", "@{pctl forkns; cd e; cmd/git/push}")
		b = git("e", "symbolic-ref", "--short", "HEAD")
		x = git("empty.git", "log", "--format=%s", b, ok=False).stdout.strip()
		check("the first commit of it pushed", a[0] and c[0] and p[0] and x == "first", a[1] + c[1] + p[1] + x)


try:
	main()
finally:
	shutil.rmtree(TMP)
print("git_remote_test: " + ("FAIL" if status else "PASS"))
sys.exit(status)
