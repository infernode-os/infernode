#!/usr/bin/env python3
# Diagnostic only (branch diag/win-heap, never merged): imgload_test run
# again and again under the Windows emulator, ROUNDS emulators of PER runs
# each, to reproduce CI's alloc:D2B (a Rawimage swept while referenced).
import os, re, subprocess, sys, time

emu, mode, rounds, per = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
targs = sys.argv[5] if len(sys.argv) > 5 else ""
os.makedirs("tmp", exist_ok=True)
with open("tmp/imgloop.sh", "w", newline="\n") as f:
	f.write("load std\nfor n in %s {\n\techo ITER $n\n\t/dis/tests/imgload_test.dis %s >[2=1]\n}\necho halt > /dev/sysctl\n" % (" ".join(str(i) for i in range(1, per + 1)), targs))
CRASH = re.compile(r"panic:|D2B|ACCESS VIOLATION|bad rectangle|faults|DOUBLE OWNER|STALE TYPE")
runs = passed = crashes = fails = hangs = 0
t0 = time.time()
for r in range(rounds):
	try:
		p = subprocess.run([emu] + mode.split() + ["-r" + os.getcwd(), "/dis/sh.dis", "/tmp/imgloop.sh"],
			stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, timeout=600)
		out, rc = p.stdout.decode("utf-8", "replace"), p.returncode
	except subprocess.TimeoutExpired as e:
		out, rc = (e.stdout or b"").decode("utf-8", "replace"), "hang"
		hangs += 1
	iters = len(re.findall(r"(?m)^ITER ", out))
	if r == 0 or iters == 0:
		print("=== round %d output (rc=%s):\n%s" % (r, rc, out[-3000:]))
	ok = len(re.findall(r"(?m)^\d+ passed(?!, [1-9])", out))
	runs += iters; passed += ok
	bad = CRASH.search(out) is not None
	if bad:
		crashes += 1
	if ok < iters or bad:
		fails += 1
		lines = out.splitlines()
		last = max([i for i, l in enumerate(lines) if l.startswith("ITER ")] or [0])
		print("=== round %d: rc=%s iters=%d passed=%d" % (r, rc, iters, ok))
		bad_i = max([i for i, l in enumerate(lines) if CRASH.search(l)] or [len(lines)-1])
		print("\n".join(lines[max(0, bad_i-40):bad_i+12]))
	sys.stdout.flush()
print("SUMMARY args=%r mode=%s rounds=%d per=%d runs=%d passed=%d bad_rounds=%d crash_rounds=%d hangs=%d secs=%.0f"
	% (targs, mode, rounds, per, runs, passed, fails, crashes, hangs, time.time() - t0))
sys.exit(1 if fails or runs == 0 else 0)
