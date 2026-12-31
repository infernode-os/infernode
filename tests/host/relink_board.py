#!/usr/bin/env python3
# relink_board.py qemu kernel "qemu's arguments" root builddir
#
# tests/host/relink_test.sh's first half on the native kernel (QEMU's virt
# machine, baremetal_test.sh runs it): tests/relinkdrive.b,
# from a card, with the JIT on and off.  The versions of the module are
# compiled here and put on the card.  It is run by the user's own profile:
# once the login is through, nothing can have the control file (lib/sh/profile).
import os, shutil, subprocess, sys, threading, time, glob

qemu, img, extra, root, build = sys.argv[1:6]
card, d = build + "/relink-card.img", build + "/relink"
rc = 0
limbo = next(iter(glob.glob(root + "/*/*/bin/limbo")), None)
if limbo is None:
	print("SKIP: virt: relink: no native limbo")
	sys.exit(0)

shutil.rmtree(d, ignore_errors=True)
src = open(root + "/tests/relink/mod.b").read()
chk, why = 'if(len s > 8) raise "refused: " + why;', 'why: con "too long";'
for v, extra_, ty, check, val in (("1", "", "int", "", "0"), ("2", why, "int", chk, "0"), ("3", why, "int", chk + " # 3", "0"),
		("4", why, "string", chk, '"x"'), ("5", "extra := 7; " + why, "int", chk, "0")):
	os.makedirs(f"{d}/v{v}")
	s = src.replace("VERSION", "v" + v).replace("\nEXTRA\n", f"\n{extra_}\n").replace("\nSPARE\n", f"\nspare: {ty};\n")
	s = s.replace("\n\tSPARESET\n", f"\n\tspare = {val};\n").replace("\n\tCHECK\n", f"\n\t{check}\n")
	open(f"{d}/v{v}/mod.b", "w").write(s)
	subprocess.run([limbo, "-I" + root + "/module", "-o", "mod.dis", "mod.b"], cwd=f"{d}/v{v}", check=True)
os.makedirs(d + "/cur")
open(d + "/cur/keep", "w").close()
def boot(c, lines, secs=600):
	open(d + "/profile", "w").write(f"""load std
echo {c} > /dev/jit
mkdir /tmp/relink
for v in v1 v2 v3 v4 v5 cur {{mkdir /tmp/relink/$v; cp /n/dos/relink/$v/* /tmp/relink/$v}}
/dis/tests/relinkdrive.dis /tmp/relink 8
""")
	subprocess.run([sys.executable, root + "/tools/mkcard.py", card, "256", f"/dis={root}/dis", f"/lib={root}/lib",
		f"/relink={d}", "/usr=", f"/usr/inferno/lib/profile={d}/profile"], check=True, stdout=subprocess.DEVNULL)
	p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio",
		"-drive", f"file={card},if=none,format=raw,id=sd", "-device", "virtio-blk-device,drive=sd", "-device", "usb-kbd"],
		stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
	buf = bytearray()
	def reader():
		while x := p.stdout.read1(4096):
			buf.extend(x)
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
				p.stdin.write(f"{l}; echo RELINK^{i}\r".encode())
				p.stdin.flush()
				if not waitfor(b"RELINK%d" % i):
					break
	finally:
		p.kill()
		p.wait()
	return buf.decode(errors="replace").replace("\r", "")

# the control file is opened once a boot: a boot for each mode
for c in ("1", "0"):
	out = boot(c, ["{echo > /dev/relink} >[2=1]"])
	late = "opened once already" in out
	print(("PASS" if late else "FAIL") + f": virt: relink: -c{c}: not to be had at the console", flush=True)
	if not late:
		rc = 1
	seen = 0
	for l in out.splitlines():
		if l.startswith("PASS: ") or l.startswith("FAIL: "):
			seen += 1
			print(l[:6] + f"virt: relink: -c{c}: " + l[6:], flush=True)
			if l.startswith("FAIL"):
				rc = 1
		elif "replacements" in l or "calls beside" in l:
			print(f"virt: relink: -c{c}: " + l, flush=True)
	if "\ndone\n" not in out or seen < 15:
		print(f"FAIL: virt: relink: -c{c}: the driver did not finish", flush=True)
		print(out[-2500:])
		rc = 1
	if "panic" in out:
		print(f"FAIL: virt: relink: -c{c}: the kernel panicked", flush=True)
		rc = 1
sys.exit(rc)
