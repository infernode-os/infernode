#!/usr/bin/env python3
# A board whose disk is an encrypted volume (diskcrypt(4),
# docs/DISK-ENCRYPTION.md): the native kernel booted from a card whose
# rootpath names a gefs on a volume, opened by a password asked for at
# the console.  baremetal_test.sh runs it on QEMU's virt machine:
#
#	cryptroot_board.py qemu kernel "qemu's arguments" root builddir
#
# The volume is made by the hosted emulator (skipped without one): a
# file on the card, with a slot for a password and gefs on it.  Then,
# booted:
#
#  1  the console asks for the password, echoing nothing; a wrong one
#     is refused, and the right one opens it: gefs on /n/gefs, where a
#     home is made
#  2  booted again, /usr is the volume's: the home read and written;
#     nothing typed is in what the console printed; lib/sh/hostcrypt
#     says the machine's files are on an encrypted volume
#  3  nothing typed at the prompt three times: the volume stays locked,
#     the machine comes up on its card, and the device holds none of
#     the home's words in clear
import os, subprocess, sys, threading, time

qemu, img, extra, root, build = sys.argv[1:6]
emu = root + "/emu/Linux/o.emu"
card, vol, st = build + "/crypt-card.img", build + "/crypt-vol.img", build + "/crypt-st"
PW, BAD = "the pass phrase of a board", "the pass phrase of a boarf"
WITNESS = "kept on the encrypted disk of a board"
rc = 0

def check(what, ok, out=""):
	global rc
	print(("PASS: " if ok else "FAIL: ") + "virt: cryptroot: " + what, flush=True)
	if not ok:
		rc = 1
		print("\n".join(out.splitlines()[-25:]))

if not os.access(emu, os.X_OK):
	# CI builds one for this; elsewhere it is not an error to have none
	if os.environ.get("GITHUB_ACTIONS"):
		check("a hosted emulator at " + emu + " to make the volume with", False)
		sys.exit(1)
	print("      virt: cryptroot: no hosted emulator at " + emu + " to make the volume with; not run")
	sys.exit(0)

# the volume, by the hosted emulator
os.makedirs(st, exist_ok=True)
with open(vol, "wb") as f:
	f.truncate(160 << 20)
script = f"""load std
d='#U*{st}/tmp'
disk/crypt init $d/vol > $d/rec >[2] /dev/null
{{sed 1q $d/rec; echo '{PW}'}} > $d/in
disk/crypt slot password -r $d/vol word < $d/in
sed 1q $d/rec | disk/gefs -K -r inferno $d/vol >[2] /dev/null
echo MADE `{{disk/crypt ls $d/vol | grep '^slot' | wc -l}}
echo halt > '#c/sysctl'
"""
open(st + "/make.sh", "w").write(script)
os.makedirs(st + "/tmp", exist_ok=True)
if os.path.lexists(st + "/tmp/vol"):
	os.remove(st + "/tmp/vol")
os.link(vol, st + "/tmp/vol")
r = subprocess.run([emu, "-c1", "-r" + root, "/dis/sh.dis", "-c",
	f"run '#U*{st}/make.sh'"],
	stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=600,
	env=dict(os.environ, ROOT=root, SDL_VIDEODRIVER="dummy"))
made = "MADE 3" in r.stdout
check("the hosted emulator makes the volume: three slots, gefs on it", made, r.stdout + r.stderr)
if not made:
	sys.exit(rc)
os.remove(st + "/tmp/vol")

open(st + "/rootpath", "w").write("gefs /n/dos/vol.img\nlocal\n")
open(st + "/skip", "w").close()
subprocess.run([sys.executable, root + "/tools/mkcard.py", card, "384"] + [f"/{d}={root}/{d}" for d in
	("dis", "lib", "fonts", "icons", "acme", "xenith")] + ["/vol.img=" + vol,
	"/rootpath=" + st + "/rootpath", "/skiplogon=" + st + "/skip"], check=True, stdout=subprocess.DEVNULL)

# what is waited for is written A^B, which the shell prints as AB: the
# console echoes what is typed at the shell
def boot(passwords, lines, secs=600):
	p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio",
		"-drive", f"file={card},if=none,format=raw,id=sd", "-device", "virtio-blk-device,drive=sd",
		"-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0", "-device", "usb-kbd"],
		stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
	buf = bytearray()
	def reader():
		while d := p.stdout.read1(4096):
			buf.extend(d)
	threading.Thread(target=reader, daemon=True).start()
	def waitfor(what, n=1):
		end = time.time() + secs
		while time.time() < end and buf.count(what) < n:
			time.sleep(.2)
		return buf.count(what) >= n
	try:
		for i, pw in enumerate(passwords):
			if not waitfor(b"password for /n/dos/vol.img: ", i + 1):
				break
			time.sleep(1)
			p.stdin.write((pw + "\r").encode())
			p.stdin.flush()
		if waitfor(b"running headless"):
			time.sleep(3)
			for i, l in enumerate(lines):
				p.stdin.write(f"{l}; echo CRYPT^{i}\r".encode())
				p.stdin.flush()
				if not waitfor(b"CRYPT%d" % i):
					break
		time.sleep(3)	# the card's last writes
	finally:
		p.kill()
		p.wait()
	return buf.decode(errors="replace").replace("\r", "")

# The volume here is a file of the card, so what gefs writes goes through
# dossrv, which writes a file's blocks to the card when the file is
# closed: gefs is halted, which closes it, before the power goes.  (A
# board's volume is a partition, written as gefs syncs.)
HALT = "echo sync > /n/gefs.adm/ctl; echo halt > /n/gefs.adm/ctl; sleep 6"
nboot = 0
def run(passwords, lines):
	global nboot
	out = boot(passwords, lines)
	nboot += 1
	open(f"{build}/crypt-console{nboot}.txt", "w").write(out)
	return out

# the home is made on the board, as its installer makes it
out = run([BAD, PW], ["mkdir -p /n/gefs/usr/inferno/lib /n/gefs/usr/inferno/tmp",
	f"echo {WITNESS} > /n/gefs/usr/inferno/witness", HALT])
check("the console says the disk is an encrypted volume", "is an encrypted volume" in out, out)
check("and asks for its password", out.count("password for /n/dos/vol.img: ") == 2, out)
check("a wrong password is refused", "that password opens none of the slots" in out or "not that password" in out, out)
check("the right one opens it: gefs on /n/gefs", "init: gefs /n/dos/vol.img on /n/gefs" in out, out)
check("neither password is on the console", PW not in out and BAD not in out, out)
check("nothing panics", "panic:" not in out, out)

out = run([PW], ["cat /usr/inferno/witness", "echo written on the board > /usr/inferno/onboard",
	"cat /usr/inferno/onboard", "echo HC `{sh /lib/sh/hostcrypt}", HALT])
check("booted again, /usr is the volume's", "init: /usr from /n/gefs/usr" in out, out)
check("the home made there is read", WITNESS + "\n" in out.split("cat /usr/inferno/witness", 1)[-1], out)
check("and written", "written on the board\n" in out.split("cat /usr/inferno/onboard", 1)[-1], out)
check("the password is not on the console", PW not in out, out)
check("hostcrypt says the machine's files are on an encrypted volume", "HC on volume /n/dos/vol.img\n" in out, out)

out = run([""], ["ls /usr/inferno/witness", "ls /n/gefs", "echo HC `{sh /lib/sh/hostcrypt}"])
check("no password given: the volume stays locked", "stays locked" in out, out)
check("and the machine comes up on its card", "running headless" in out and "CRYPT1" in out, out)
check("and hostcrypt does not say they are", "\nHC " in out and "HC on" not in out, out)
check("without the volume's home", WITNESS + "\n" not in out and "init: gefs /n/dos/vol.img on /n/gefs" not in out, out)
dev = open(card, "rb").read()
check("the card holds none of the home in clear", WITNESS.encode() not in dev and b"written on the board" not in dev)
sys.exit(rc)
