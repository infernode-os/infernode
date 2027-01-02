#!/usr/bin/env python3
# The attack tests of signed modules (tests/host/sign/st.b, sign(3)) in the native
# kernel, on QEMU's virt machine, from a card:
#
#	sign_board.py qemu kernel "qemu's arguments" root builddir
import os, re, shutil, subprocess, sys, threading, time

qemu, img, extra, root, build = sys.argv[1:6]
card, tree, here = build + "/sign-card.img", build + "/sign-tree", root + "/tests/host/sign"
limbo = [root + "/" + d + "/bin/limbo" for d in ("MacOSX/arm64", "MacOSX/amd64", "Linux/amd64", "Linux/arm64")]
limbo = next(l for l in limbo if os.path.exists(l))
shutil.rmtree(tree, ignore_errors=True)
skip = {"dis": ["tests", "wm", "xenith", "alphabet", "veltro", "matrix", "math", "install", "dict", "nn", "mpeg", "charon"], "dis/lib": ["js", "web"],
	"lib": ["osk", "js", "unidata", "web", "veltro", "certs", "matrix", "convcs", "bidi"]}
for d in "dis", "lib":
	shutil.copytree(f"{root}/{d}", f"{tree}/{d}", ignore=lambda p, n: skip.get(os.path.relpath(p, root), []))
os.makedirs(tree + "/sign")
for m in "v1", "v2", "st":
	subprocess.run([limbo, "-I" + root + "/module", "-I" + here, "-o", f"{tree}/sign/{m}.dis", f"{here}/{m}.b"], check=True)
open(tree + "/skip", "w").close()
# run by the user's own profile: once the login is through, nothing can have
# /dev/relink, which opens once (lib/sh/profile)
open(tree + "/profile", "w").write("""load std
memfs -m 200000000 /tmp
mkdir -p /tmp/s
cp /n/dos/sign/v1.dis /n/dos/sign/v2.dis /tmp/s
/n/dos/sign/st.dis
echo SIGN^END
""")
subprocess.run([sys.executable, root + "/tools/mkcard.py", card, "256", f"/dis={tree}/dis", f"/lib={tree}/lib", "/usr=", f"/usr/inferno/lib/profile={tree}/profile", f"/sign={tree}/sign", f"/skiplogon={tree}/skip"],
	check=True, stdout=subprocess.DEVNULL)
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio", "-drive", f"file={card},if=none,format=raw,id=sd",
	"-device", "virtio-blk-device,drive=sd"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
	while d := p.stdout.read1(4096):
		buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
def waitfor(what, secs):
	end = time.time() + secs
	while time.time() < end and what not in buf and b"panic:" not in buf:
		time.sleep(.2)
	return what in buf
try:
	waitfor(b"SIGNEND", 1200)
	time.sleep(1)
finally:
	p.kill()
	p.wait()
o = buf.decode(errors="replace").replace("\r", "")
open(build + "/sign-console", "w").write(o)
for l in re.findall(r"^(?:; )*(pass|FAIL)  (.*)$", o, flags=re.M):
	print(("PASS" if l[0] == "pass" else "FAIL") + ": virt: sign: " + l[1].strip())
m = re.search(r"RESULT pass (\d+) fail (\d+)", o)
ok = m and m.group(2) == "0" and "panic:" not in o
print(("PASS" if ok else "FAIL") + ": virt: sign: " + (m.group(0) if m else "did not finish: " + o[-600:]))
sys.exit(not ok)
