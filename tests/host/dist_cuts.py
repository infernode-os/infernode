#!/usr/bin/env python3
#
# dist_cuts.py EMU ROOT DIR MODE [SECONDS [SEED]] - dist(8) stopped at
# random moments, for tests/host/distboot_test.sh.  A small root of its
# own (the shell, the commands /lib/sh/dist runs and what they load) is
# started, marked done and given releases, and the copy it chooses to boot
# compared here, file by file, with the releases.
#
#  K  the emulator killed anywhere in start, done and install: what is
#     booted next is one release exactly.
#  P  the power gone: killed, and half the files written since the boot
#     ended (or, in a boot, since it began) empty or cut short, as a disk
#     may have them.  Booted next is the last release that finished a boot
#     or the new one, exactly, never older: the copy to fall back to is
#     made as a boot ends, not as a release is installed.
#  L  a release whose libraries the commands that install it cannot use:
#     installed whole.
#  F  the disk full (a small tmpfs; Linux, where a user may mount one): not
#     installed, and no file of the running copy changed (an empty
#     directory of the release's may stay).  And a boot with the disk full makes
#     room of a copy half put, and does not throw a good one away for want
#     of room to check it.
#
import os, random, re, shutil, signal, subprocess, sys, time

emu, root, top, mode = sys.argv[1:5]
secs = float(sys.argv[5]) if len(sys.argv) > 5 else 20
seed = int(sys.argv[6]) if len(sys.argv) > 6 else random.randrange(1 << 30)
random.seed(seed)
R = top + "/small"

def copy(f):
	os.makedirs(os.path.dirname(f"{R}/{f}"), exist_ok=True)
	shutil.copy(f"{root}/{f}", f"{R}/{f}")

for d in "dev env net prog chan fd n mnt/dist tmp usr rel st".split():
	os.makedirs(f"{R}/{d}")
for f in ["dist", "distboot", "core"]:
	copy("lib/sh/" + f)
copy("lib/dist/parts")	# of them it has these, and acme is put in place after
parts = ["acme", "dis", "lib"]
for f in "sh emuinit echo tr unmount cat cd fs sha1sum sort uniq comm cmp cp mv rm mkdir grep sed ftest wc bind post mount sleep".split():
	if os.path.exists(f"{root}/dis/{f}.dis"):
		copy(f"dis/{f}.dis")
for d in ["sh", "fs", "lib/crypt"]:
	shutil.copytree(f"{root}/dis/{d}", f"{R}/dis/{d}")
for f in "arg bufio string readdir regex fslib fsfilter env filepat daytime names workdir post9p".split():
	if os.path.exists(f"{root}/dis/lib/{f}.dis"):
		copy(f"dis/lib/{f}.dis")

def tree(d):
	t = {}
	for r, _, fs in os.walk(d):
		for f in fs:
			p = os.path.join(r, f)
			t[os.path.relpath(p, d)] = open(p, "rb").read()
	return t

def whole(d):	# what a release is
	return {p + "/" + f: b for p in parts for f, b in tree(d + "/" + p).items()}

os.makedirs(R + "/acme/dis")
for i in range(10):
	open(f"{R}/acme/dis/cmd{i}", "w").write(str(i) * 500)
for i in range(30):	# and data
	open(f"{R}/lib/data{i}", "w").write(str(i) * 3000)
trees = {"shipped": whole(R)}
for n in "1234":
	d = f"{R}/rel/{n}"
	for p in parts:
		shutil.copytree(f"{R}/{p}", f"{d}/{p}")
	for i, f in enumerate(sorted(trees["shipped"])):
		if i % 2 == int(n) % 2:
			open(f"{d}/{f}", "ab").write(b"\n#" + n.encode())
	if n == "4":
		for l in ["string", "arg", "bufio", "readdir"]:
			shutil.copy(f"{R}/dis/lib/regex.dis", f"{d}/dis/lib/{l}.dis")
	os.makedirs(d + "/lib/only" + n)
	open(f"{d}/lib/only{n}/file", "w").write(n)
	trees[n] = whole(d)

def reset(st):
	for f in os.listdir(st):
		p = f"{st}/{f}"
		shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
	open(st + "/on", "w").close()

def start(before, after):	# requests, those after UP to be interrupted
	d = f"'#U*{R}/st'"
	sh = "/lib/sh/distboot "
	# each request from the shell's own name space, with /dis as it was:
	# start, which binds the copy, last to change it
	c = f"load std; distdir={d}; " + "".join(f"run {sh}{x}; " for x in before) + "echo UP; " + "".join(f"run {sh}{x}; " for x in after) + "echo halt > /dev/sysctl"
	return subprocess.Popen([emu, "-c" + mode, "-r" + R, "/dis/sh.dis", "-c", c], stdin=subprocess.DEVNULL,
		stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)

def kill(p):
	try:
		os.killpg(p.pid, signal.SIGKILL)
	except ProcessLookupError:
		pass
	except PermissionError:	# macOS: of one that is exiting, or has and is not waited for
		p.wait(10)
	return p.communicate()[0].decode(errors="replace")

def run(cmds):
	p = start([], cmds)
	try:
		return p.communicate(timeout=60)[0].decode(errors="replace")
	except subprocess.TimeoutExpired:
		fail("hung", kill(p))

def cut(before, after, most):	# killed within most seconds of UP; when UP was
	p = start(before, after)
	for l in p.stdout:
		if b"UP" in l:
			break
	t0 = time.time()
	time.sleep(random.uniform(0, most))
	kill(p)
	return t0

def ran():
	r = open(R + "/st/run").read().strip()
	if r not in ("a", "b"):
		return "the tree shipped"
	t = whole(f"{R}/st/{r}")
	for n in trees:
		if t == trees[n]:
			return n
	return None

def fail(what, o):
	print(f"FAIL: -c{mode}: {what} (seed {seed})\n{o[-600:]}")
	sys.exit(1)

open(R + "/st/on", "w").close()
t = time.time()
o = run(["start", "done", "install /rel/1 1"])
span = (time.time() - t) * 1.1
o += run(["start"])
if ran() != "1":
	fail(f"K: release 1 not installed: {ran()}", o)

# K
t = time.time()
cuts = 0
seen = set()
while time.time() - t < secs/2 or cuts < 8 or len(seen) < 2:
	n = random.choice("123")
	cut([], ["start", "done", f"install /rel/{n} {n}", "status"], span)
	cuts += 1
	o = run(["start"] + random.choice([["done"], []]))
	w = ran()
	if w not in trees:
		fail(f"K: what is booted after cut {cuts}: {w}", o)
	seen.add(w)
run(["start", "done"])
for n in "12":	# whatever was given up, one of these can be installed
	o = run(["start", "done", f"install /rel/{n} {n}"]) + run(["start", "done"])
	if ran() == n:
		break
else:
	fail("K: no release installed after the cuts", o)
print(f"PASS: -c{mode}: K: killed {cuts} times, one release exactly each time after (booted: {', '.join(sorted(seen))})")

# P
def damage(since):
	n = 0
	for r, _, fs in os.walk(R + "/st"):
		for f in fs:
			p = os.path.join(r, f)
			s = os.stat(p)
			if s.st_mtime >= since - .02 and s.st_size > 0 and random.random() < .5:
				os.truncate(p, random.choice([0, s.st_size // 2]))
				n += 1
	return n

t = time.time()
cuts = hurt = new = 0
while time.time() - t < secs/2 or cuts < 6 or hurt == 0:
	o = run(["start", "done"])
	good = ran()
	if good not in trees:
		fail(f"P: no release boots: {good}", o)
	n = random.choice([x for x in "123" if x != good])
	inst = f"install /rel/{n} {n}"
	if random.random() < .3:	# in the boot after an install
		run(["start", "done", inst])
		time.sleep(.1)
		hurt += damage(cut([], ["start", "done"], span*.7))
	else:
		# the copies are on the disk by the time a release comes
		o = run(["start", "done"])
		time.sleep(.1)
		hurt += damage(cut(["start", "done"], [inst], span))
	cuts += 1
	o = run(["start"])
	w = ran()
	if w not in (good, n):
		fail(f"P: power cut {cuts}: {good} was good, {n} the new one, booted {w}", o)
	new += w == n
print(f"PASS: -c{mode}: P: {cuts} power cuts, {hurt} files lost or cut short: the last good release or the new one each time (the new one {new} times)")

# L
reset(R + "/st")
o = run(["start", "done", "install /rel/1 1"]) + run(["start", "done", "install /rel/4 4"])
if ran() != "4":
	fail(f"L: a release with other libraries installed: {ran()}", o)
print(f"PASS: -c{mode}: L: a release whose libraries the commands cannot use, whole")

# F
reset(R + "/st")
size = sum(len(b) // 4096 + 1 for b in trees["shipped"].values()) * 4	# K
script = f"""mount -t tmpfs -o size={size*5//2}k none '{R}/st' || exit 77
touch '{R}/st/on'
'{emu}' -c{mode} '-r{R}' /dis/sh.dis -c "load std; distdir='#U*{R}/st'; run /lib/sh/distboot start; run /lib/sh/distboot done; run /lib/sh/distboot install /rel/1 1; echo halt > /dev/sysctl" < /dev/null
for p in dis lib; do diff -r "{R}/$p" "{R}/st/$(cat '{R}/st/run')/$p"; done | grep -v ': only1$' | grep -q . || echo SAME
# full to the last block, and a copy left half put: it makes room to check the other
b() {{ '{emu}' -c{mode} '-r{R}' /dis/sh.dis -c "load std; distdir='#U*{R}/st'; run /lib/sh/distboot start; echo halt > /dev/sysctl" < /dev/null; }}
cd '{R}/st'; rm -f new old names oldnames newdirs olddirs want got now; [ -e a/list ] && [ -e b/list ] && rm a/list
dd if=/dev/zero of=fill bs=4k 2> /dev/null; b; echo "HALF $(cat run) $(ls -d a b 2> /dev/null | tr '\n' ' ')"
# and with nothing to give up: not booted, not thrown away either, and booted once there is room
rm -f now; dd if=/dev/zero of=fill2 bs=1k 2> /dev/null; b; ls */list; echo "NONE $(cat run)"
rm fill fill2; b; echo "ROOM $(cat run)"
"""
p = subprocess.run(["unshare", "-rm", "sh", "-c", script], capture_output=True, text=True, timeout=100) if shutil.which("unshare") else None
if p is None or p.returncode == 77 or "UP" not in p.stdout and "SAME" not in p.stdout and "unshare" in p.stderr:
	print(f"SKIP: -c{mode}: F: cannot mount a small disk here")
elif "SAME" in p.stdout and "release 1: not installed" in p.stdout + p.stderr:
	print(f"PASS: -c{mode}: F: the disk full: not installed, and the running copy as it was")
	if "HALF b b " in p.stdout and "ROOM b" in p.stdout and "NONE a" not in p.stdout:
		print(f"PASS: -c{mode}: F: and at boot: room made of a copy half put, and a good one not thrown away unchecked")
	else:
		fail("F: a boot with the disk full", p.stdout + p.stderr)
else:
	fail("F: the disk full", p.stdout + p.stderr)
