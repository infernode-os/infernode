#!/usr/bin/env python3
# A board that asked for updates (dist(8), docs/UPDATES.md): the native
# kernel booted from one card, again and again, as restarts are.
# baremetal_test.sh runs it on QEMU's virt machine:
#
#	dist_board.py qemu kernel "qemu's arguments" root builddir
#
#  1  nothing installed: the tree on the card runs, and a release is put
#     in a copy of the card's for the next restart
#  2  osinit puts that over /dis, read-only, before it starts anything;
#     the login's end marks it good; the drivers compiled into the kernel
#     are the kernel's still
#  3  a file of the copy changed on the card: said, not used, and the
#     machine's other copy of the release runs, or the tree on the card
#  4  a release published for it by a server beside it (tests/dist/publish.sh,
#     in the hosted emulator; left out where there is none), over a connection
#     each end of which shows its certificate: refused with one signature of
#     the two, put on the card with both, nobody doing anything, and what the
#     next boot runs.  The start-up program had the lock for good, so no
#     board's watcher ever dialled, and the kernel had no #d for it to mount
#     its connection by.
#  5  one published after that is put under the programs that run, off the
#     card, and a module of it in the place of the one they have (relink(1)):
#     styx(2) with a flaw, under a video server whose every frame a client
#     here checks and which it attacks before and after (relink/stream.py)
import glob, os, re, shutil, subprocess, sys, threading, time

qemu, img, extra, root, build = sys.argv[1:6]
card, rel = build + "/dist-card.img", build + "/dist-rel"
rc = 0
video, size = 17335, "160x120@10"
stream = [sys.executable, root + "/tests/host/relink/stream.py"]

def check(what, ok, out=""):
	global rc
	print(("PASS: " if ok else "FAIL: ") + "virt: dist: " + what, flush=True)
	if not ok:
		rc = 1
		print("\n".join(l for l in out.splitlines() if "dist" in l or "^" in l or "DIST" in l)[-1500:])

# what is waited for is written A^B, which the shell prints as AB: the
# console echoes what is typed
def boot(lines, secs=1200, then=None):
	p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio",
		"-drive", f"file={card},if=none,format=raw,id=sd", "-device", "virtio-blk-device,drive=sd",
		"-netdev", f"user,id=n0,hostfwd=tcp:127.0.0.1:{video}-:{video}", "-device", "virtio-net-device,netdev=n0", "-device", "usb-kbd"],
		stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
	buf = bytearray()
	def reader():
		with open(build + "/dist-console", "wb", 0) as f:
			while d := p.stdout.read1(4096):
				buf.extend(d)
				f.write(d)
	threading.Thread(target=reader, daemon=True).start()
	def waitfor(what):
		end = time.time() + secs
		while time.time() < end and what not in buf:
			time.sleep(.2)
		return what in buf
	try:
		if waitfor(b"running headless"):
			time.sleep(3)
			for i, l in enumerate(lines):
				p.stdin.write(f"{l}; echo DIST^{i}\r".encode())
				p.stdin.flush()
				t0 = time.time()
				if not waitfor(b"DIST%d" % i):
					break
				if time.time() - t0 > 30:
					print(f"virt: dist: {l.split(';')[0]}: {time.time() - t0:.0f} s", flush=True)
			if then:
				then(waitfor)
		time.sleep(2)	# the card's last writes
	finally:
		p.kill()
		p.wait()
	# the prompt can come after the echo of what was typed, and so before its output
	return re.sub(r"^(; )+", "", buf.decode(errors="replace").replace("\r", ""), flags=re.M)

shutil.rmtree(rel, ignore_errors=True)
# What a board with no display runs, on the card and in the releases alike: each
# start reads every file of a release, and an emulated card and processor took a
# quarter of an hour over all of it.  A whole release is dist_parts_test.sh's.
left = {"dis": ["tests", "wm", "xenith", "alphabet", "veltro", "matrix", "math", "install", "dict", "nn", "mpeg"], "dis/lib": ["js", "web"],
	"lib": ["osk", "js", "unidata", "web", "veltro", "certs", "matrix", "convcs", "bidi"], "icons": ["ui"]}
few = {"man/1": ["ls"], "module": ["sys.m"]}	# these alone
few["man"] = ["1"]
def leave(d, n):
	d = os.path.relpath(d, root)
	return [f for f in n if f not in few[d]] if d in few else left.get(d, [])
tree = build + "/dist-tree"
shutil.rmtree(tree, ignore_errors=True)
for d in ["dis", "lib", "acme", "icons", "man", "module", "xenith"]:	# lib/dist/parts; the board has no /man or /module
	shutil.copytree(f"{root}/{d}", f"{tree}/{d}", ignore=leave)
shutil.copytree(tree, rel)
os.makedirs(rel + "/mnt/dist"); open(rel + "/mnt/dist/.gitkeep", "w").close()
open(rel + "/acme/dis/distacme", "w").write("acme1\n")
open(rel + "/lib/distlib", "w").write("lib1\n")
open(rel + "/dis/distmark", "w").write("release1\n")
os.makedirs(build + "/dist-st", exist_ok=True)
open(build + "/dist-st/on", "w").close()
# most of the copy is there already, as after any release but the first:
# all of it is a thousand files, five minutes of an emulated card
shutil.rmtree(build + "/dist-st/a", ignore_errors=True)
shutil.copytree(rel, build + "/dist-st/a")
shutil.rmtree(build + "/dist-st/a/dis/lib/crypt")
shutil.rmtree(build + "/dist-st/a/dis/ndb")
shutil.rmtree(build + "/dist-st/a/lib/ndb")
open(build + "/dist-st/a/dis/gone.dis", "w").write("not in the release")
subprocess.run(stream + ["clip", build + "/dist-clip.y4m", size], check=True)
open(build + "/dist-rootpath", "w").write("local\n")

# The server, its two signers and the certificates, all made for the test
emu = next(iter(glob.glob(root + "/emu/*/o.emu")), None)
srv, port, server = root + "/tmp/dist-board", 17330, None	# in the tree: a key's name does not begin with a #
def inferno(script):
	subprocess.run([emu, "-c1", "-r" + root, "/dis/sh.dis", "-c", "load std; d=/tmp/dist-board; " + script + "; echo halt > /dev/sysctl"],
		stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300)
def told(l=None):	# a line of publish.sh's, and its answer
	want = "did " + l + "\n" if l else "ready\n"
	had = open(srv + "/out").read().count(want)
	if l:
		os.write(req, (l + "\n").encode())
	end = time.time() + 240
	while time.time() < end and open(srv + "/out").read().count(want) <= (had if l else 0):
		time.sleep(.2)
	return time.time() < end
if emu:
	shutil.rmtree(srv, ignore_errors=True)
	os.makedirs(srv + "/keys")
	shutil.copytree(rel, srv + "/rel2")
	open(srv + "/rel2/dis/distmark", "w").write("release2\n")
	inferno("cd $d; auth/createsignerkey -f $d/keys/signer dist-signer; k='key='^$d^/keys/signer; auth/mkauthinfo -k $k `{cat /dev/user} $d/keys/server; auth/mkauthinfo -k $k board $d/keys/board")
	# release 2 has a flaw in a module that every file server has, release 3 has not
	shutil.copytree(srv + "/rel2", srv + "/rel3")
	open(srv + "/rel3/dis/distmark", "w").write("release3\n")
	limbo = next(iter(glob.glob(root + "/*/*/bin/limbo")), None)
	styx = open(root + "/appl/lib/styx.b").read()
	good = "if(count < 0 || count > len f-O)"
	assert good in styx
	open(srv + "/styx.b", "w").write(styx.replace(good, "if(count > len f-O)"))
	subprocess.run([limbo, "-I" + root + "/module", "-o", srv + "/rel2/dis/lib/styx.dis", srv + "/styx.b"], check=True)
	inferno("cd $d; for r in 2 3 {sh /lib/sh/dist $d list $d/rel^$r `{sed -n 's,^([a-z]+)$,\\1,p' /lib/dist/parts} > $d/rel^$r^/list}")
	os.mkfifo(srv + "/req")
	req = os.open(srv + "/req", os.O_RDWR)
	server = subprocess.Popen([emu, "-c1", "-r" + root, "/dis/sh.dis", "/tests/dist/publish.sh", "/tmp/dist-board", str(port), "a,b"],
		stdin=subprocess.DEVNULL, stdout=open(srv + "/out", "w"), stderr=subprocess.STDOUT)
	told()
	st = build + "/dist-st"
	os.makedirs(st + "/keys", exist_ok=True)
	for k in "a", "b":
		shutil.copy(f"{srv}/{k}.pub", f"{st}/keys/{k}")
	shutil.copy(srv + "/keys/board", st + "/cert")
	open(st + "/from", "w").write(f"tcp!10.0.2.2!{port} tcp!10.0.2.2!{port+1}\n")
open(build + "/dist-skip", "w").close()
subprocess.run([sys.executable, root + "/tools/mkcard.py", card, "256"] + [f"/{d}={tree}/{d}" for d in
	("dis", "lib", "icons", "acme", "xenith")] + ["/usr=", "/usr/inferno/dist=" + build + "/dist-st",
	"/rel1=" + rel, "/clip.y4m=" + build + "/dist-clip.y4m", "/rootpath=" + build + "/dist-rootpath", "/skiplogon=" + build + "/dist-skip"], check=True, stdout=subprocess.DEVNULL)

t = time.time()
o = boot(["run /lib/sh/distboot status", "run /lib/sh/distboot install /n/dos/rel1 1"])
check("the tree on the card, before any release", "\nrunning the tree shipped\n" in o, o)
check("a release put on the card for the next restart", "\nrelease 1 starts at the next restart\n" in o, o)
check("nothing panics", "panic:" not in o, o)

o = boot(["cat /dis/distmark", "cat /lib/distlib", "cat /acme/dis/distacme", "sh -c 'echo x > /lib/scribble'", "ls /lib/ndb/common", "run /lib/sh/distboot status", "sh -c 'echo x > /dis/scribble'", "rm /dis/distmark",
	"echo GONE^IS `{ftest -e /dis/gone.dis; echo $status}", "echo PROTO^DIR `{ls -d /dis/lib/crypt/proto}", "echo MOUNTS^IS `{ns | grep 'mnt/dist/dis ' | wc -l}",
	"echo x >> /n/dos/usr/inferno/dist/a/dis/date.dis"])	# the last, for the boot after
i, j = o.find("init: dist:"), o.find("release1\n")
check("the next boot runs the release", j >= 0 and "\nrunning a 1\n" in o, o)
check("put there by osinit", 0 <= i < j, o)
check("good once the boot is through", "\ngood a 1\n" in o, o)
check("which cannot be written", "scribble: mounted directory forbids creation" in o or "scribble: file system read only" in o or "scribble: permission denied" in o, o)
check("its /lib too", "\nlib1\n" in o and "/lib/ndb/common\n" in o and "/lib/scribble" in o, o)
check("Acme's commands the release's", "\nacme1\n" in o, o)
check("nor removed", "rm: /dis/distmark:" in o, o)
check("its empty directory there", "PROTODIR /dis/lib/crypt/proto\n" in o, o)
check("what the release has not, gone", "GONEIS false\n" in o, o)
check("once, whatever logs in", "MOUNTSIS 1\n" in o, o)
check("the kernel's own drivers still loaded, from its own root", "kbdusb" in o and "cannot load" not in o and "usage: touch" not in o, o)
check("the login finished on it", "running headless" in o and "panic:" not in o, o)

o = boot(["run /lib/sh/distboot status"])
check("a changed file said", "dis/date.dis is not as in the release" in o, o)
# the other copy, made once a boot is through, or the tree on the card where there was no time for one
check("and not run: what is good is", ("\nrunning b 1\n" in o or "\nrunning the tree shipped\n" in o) and "panic:" not in o, o)
if server:
	seen = {}
	def published(waitfor):
		told("archive 2"), told("sign a 2"), told("wake one")
		end = time.time() + 240
		while time.time() < end and " b: nothing signed yet" not in open(srv + "/reports").read():
			time.sleep(1)
		seen["one"] = open(srv + "/reports").read()
		told("sign b 2"), told("wake two")
		seen["two"] = waitfor(b"release 2 starts at the next restart")
	o = boot([], then=published)
	check("the server is told by the board, under its name, that a release has one signature of two", "\nboard failed - running shipped b: nothing signed yet" in "\n" + seen.get("one", ""), seen.get("one", ""))
	check("a release published and signed by both is put on the card, nobody doing anything", seen.get("two", False), o)
	o = boot(["cat /dis/distmark", "run /lib/sh/distboot status"])
	check("and is what the next boot runs", "\nrelease2\n" in o and "\nrunning a 2\n" in o and "\ngood a 2\n" in o and "panic:" not in o, o)
	def third(waitfor):
		cam = subprocess.Popen(stream + [root, "1", "/tmp/dist-board", f"127.0.0.1:{video}", build + "/dist-console", size, "5"],
			stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
		while cam.poll() is None and not os.path.exists(srv + "/ready"):
			time.sleep(.2)
		told("publish 3")
		seen["runs"] = waitfor(b"release 3 is running")
		seen["patched"] = waitfor(b"distwatch: release 3: modules replaced")
		time.sleep(1)
		open(srv + "/patched", "w").close()
		seen["cam"] = cam.communicate()[0]
	# the copy to fall back to is made first, and every file of a release is hashed three times on an emulated card
	# the clip in memory: a camera is not read off the card, and three servers of it left the card no time for anything else;
	# few frames of it held, as programs have 32 MB on this board
	o = boot(["cp /n/dos/clip.y4m /tmp/clip.y4m", "listen -A 'tcp!*!%d' {vid9p -w 5 -r /tmp/clip.y4m}" % video], 3600, then=third)
	for l in seen.get("cam", "").splitlines():
		if l[:4] in ("PASS", "FAIL"):
			check("a camera's server: " + l.split(": ", 2)[2], l[:4] == "PASS", o)
	check("a camera's stream through it", "no frame waited" in seen.get("cam", ""), seen.get("cam", "") + o)
	check("one published while that runs is put under the programs that run", seen.get("runs", False), o)
	check("and its module in the place of the one they have", seen.get("patched", False) and re.search(r"/dis/lib/styx\.dis: replaced .*left in the old 0;", o) and "panic:" not in o, o)
	o = boot(["cat /dis/distmark", "run /lib/sh/distboot status"])
	check("and it is what the next boot runs", "\nrelease3\n" in o and "\nrunning a 3\n" in o and "panic:" not in o, o)
	server.kill()
	shutil.rmtree(srv)
else:
	print("virt: dist: no hosted emulator: nothing published to the board")
print(f"virt: dist: {time.time() - t:.0f} s")
shutil.rmtree(rel); os.remove(card)
sys.exit(rc)
