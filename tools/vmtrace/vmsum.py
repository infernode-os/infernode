#!/usr/bin/env python3
# vmsum.py trace t0 t1 step
#
# Who held the VM, from a trace of the emulator's VM lock (an emu built
# with trace.patch, run with VMTRACE=file): for each slice of step
# seconds from t0 to t1 (seconds from the emulator's start), how long
# the VM was held and by which modules' threads, and which waited
# longest for it or to run; then the totals.  A thread is named by the
# module it ran most.  It answers "is this load waiting or working":
# BBC News with its scripts on held the VM 95% of its 22 seconds, Js
# 14.0 s, Layout 4.6, the idle collector 1.6 (docs/JS-ENGINE.md).
import sys, collections
fn = sys.argv[1]
t0, t1, step = float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
import os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'vmreplay.py')).read()
src = src[:src.rindex('main()')]
g = {}
exec(compile(src, 'vmreplay', 'exec'), g)
ev, names, wall = g['load'](fn)
GCB, GCI = g['GCB'], g['GCI']
st = {}; last = {}; burstmod = {}
nb = int((t1 - t0) / step)
run = [collections.Counter() for _ in range(nb)]     # entity -> ns running
wait = [collections.Counter() for _ in range(nb)]    # entity -> ns ready or waiting for the VM
modtime = collections.defaultdict(collections.Counter)
burst = collections.Counter()
def add(tab, e, a, b):
    a = max(a, t0 * 1e9); b = min(b, t1 * 1e9)
    while a < b:
        k = int((a / 1e9 - t0) / step)
        if k >= nb: break
        e1 = min(b, (t0 + (k + 1) * step) * 1e9)
        tab[k][e] += e1 - a
        a = e1
for t, ty, a, b in ev:
    if ty in (6, 9):
        continue
    if ty == 14:
        modtime[a][b] += burst[a]; burst[a] = 0
        continue
    s = st.get(a)
    if s is not None:
        if s == 'RUN':
            add(run, a, last[a], t); burst[a] += t - last[a]
        elif s in ('VMWAIT', 'READY'):
            add(wait, a, last[a], t)
    last[a] = t
    if ty in (1, 5, 10, 12): st[a] = 'RUN'
    elif ty == 2: st[a] = 'READY' if b else 'BLOCK'
    elif ty == 3: st[a] = 'HOST'
    elif ty == 4: st[a] = 'VMWAIT'
    elif ty == 7: st[a] = 'KBLOCK'
    elif ty == 8: st[a] = 'HOST'
    elif ty in (11, 13): st[a] = 'REST'
def lab(i):
    if i == GCB: return 'gc'
    if i == GCI: return 'idlegc'
    m = modtime.get(i)
    if not m: return 'prog'
    return names.get(m.most_common(1)[0][0], '?')
tot = collections.Counter(); wtot = collections.Counter()
print("slice      held  " + "top holders (ms)")
for k in range(nb):
    by = collections.Counter(); wb = collections.Counter()
    for e, v in run[k].items(): by[lab(e)] += v
    for e, v in wait[k].items(): wb[lab(e)] += v
    for l, v in by.items(): tot[l] += v
    for l, v in wb.items(): wtot[l] += v
    print("%4.0f-%-4.0f %5.0f  %s | waiting: %s" % (t0 + k * step, t0 + (k + 1) * step, sum(by.values()) / 1e6,
        " ".join("%s %.0f" % (l, v / 1e6) for l, v in by.most_common(6) if v > 2e7),
        " ".join("%s %.0f" % (l, v / 1e6) for l, v in wb.most_common(4) if v > 5e7)))
print("total held %.0f ms of %.0f: %s" % (sum(tot.values()) / 1e6, (t1 - t0) * 1e3, " ".join("%s %.0f" % (l, v / 1e6) for l, v in tot.most_common(14))))
print("total waiting for the VM or to run: %s" % " ".join("%s %.0f" % (l, v / 1e6) for l, v in wtot.most_common(10)))
