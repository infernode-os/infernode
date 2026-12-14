#!/usr/bin/env python3
# vmreplay.py trace
#
# Replays a trace of the emulator's VM lock (an emu built with
# trace.patch, run with VMTRACE=file) as if the VM could run several
# Progs at once: on 1, 2, 3, 4 and any number of cores, and as
# several VMs each with a lock of its own.  docs/JS-ENGINE.md, "The VM
# lock: what several cores would give", says what it models and what
# it does not.  The run traced is tests/js/jspage.dis -q -w 5000 on a
# trivial page and then the page measured; the load is from jspage's
# open of the second page to its "shown".
import sys, struct, heapq, collections
GCB, GCI = 2000000001, 2000000002

def load(fn):
    d = open(fn, 'rb').read()
    tsc0, ns0, tsc1, ns1, n = struct.unpack_from('<QqQqq', d, 0)
    scale = (ns1 - ns0) / (tsc1 - tsc0)
    ev = []
    off = 40
    for i in range(n):
        t, a, b, ty, _ = struct.unpack_from('<Qiiii', d, off + 24*i)
        ev.append(((t - tsc0) * scale, ty, a, b))
    names = {}
    rest = d[off + 24*n:]
    while len(rest) > 2:
        i = (rest[0] << 8) | rest[1]
        e = rest.index(b'\n')
        names[i] = rest[2:e].decode('latin1')
        rest = rest[e+1:]
    ev.sort(key=lambda x: x[0])
    return ev, names, (ns1 - ns0)

class Ent:
    __slots__ = ('id', 'st', 'prev', 'last', 'steps', 'dpend', 'kpend', 'cpu', 'mods', 'burst', 'vmwait', 'ready', 'host', 'kblk')
    def __init__(s, id):
        s.id = id; s.st = 'NEW'; s.prev = None; s.last = None; s.steps = []
        s.dpend = None; s.kpend = None; s.cpu = 0.0; s.mods = collections.Counter(); s.burst = 0.0
        s.vmwait = 0.0; s.ready = 0.0; s.host = 0.0; s.kblk = 0.0

WLOG = []
WDUR = {}
ABSW = set()
IGNW = set()
def build(ev, gcmode):
    ents = {}
    wakes = []      # wid -> (orig time, emitter or None)
    stats = collections.Counter()
    def E(i):
        e = ents.get(i)
        if e is None:
            e = ents[i] = Ent(i)
        return e
    def close(e, t):
        if e.last is None:
            e.last = t
            if e.st == 'NEW' and e.dpend is not None:
                if wakes[e.dpend][1] is not None: e.steps.append(('w', e.dpend)); ABSW.add(e.dpend)
                e.dpend = None
            return
        d = t - e.last
        e.last = t
        st = e.st
        if st == 'RUN':
            e.steps.append(('c', d)); e.cpu += d; e.burst += d
        elif st in ('HOST', 'NEW'):
            if d > 0: e.steps.append(('h', d)); e.host += d
        elif st == 'VMWAIT':
            e.vmwait += d
        elif st == 'READY':
            e.ready += d
        elif st == 'DBLOCK':
            if e.dpend is not None:
                wt, em = wakes[e.dpend]
                e.ready += t - wt
                WLOG.append((e.id, em, wt - (t - d), t - wt, t)); WDUR[e.dpend] = max(0.0, wt - (t - d))
                if em is None:
                    e.steps.append(('h', max(0.0, wt - (t - d))))
                else:
                    e.steps.append(('w', e.dpend))
                e.dpend = None
            else:
                stats['dblock without wake'] += 1
                e.ready += d
        elif st == 'KBLOCK':
            e.kblk += d
            if e.kpend is not None and wakes[e.kpend][1] is not None:
                e.steps.append(('w', e.kpend)); WDUR[e.kpend] = d
            else:
                e.steps.append(('h', d))
                stats['kblock kept'] += 1
            e.kpend = None
    for t, ty, a, b in ev:
        if ty in (6, 9):
            if a == b:
                continue
            tgt = E(a)
            wid = len(wakes)
            if b == 0 or (gcmode == 'drop' and b in (GCB, GCI)) or b == GCI:
                wakes.append((t, None))
            else:
                em = E(b)
                close(em, t)
                em.steps.append(('e', wid))
                wakes.append((t, b))
            if ty == 6:
                tgt.dpend = wid
            else:
                tgt.kpend = wid
            continue
        if ty == 14:
            e = E(a); e.mods[b] += e.burst; e.burst = 0.0
            continue
        e = E(a)
        close(e, t)
        if ty == 1: e.st = 'RUN'
        elif ty == 2:
            if b: e.st = 'READY'
            else: e.st = 'DBLOCK'; e.dpend = None; e.burst = 0.0
        elif ty == 3: e.st = 'HOST'
        elif ty == 4: e.st = 'VMWAIT'
        elif ty == 5: e.st = 'RUN'
        elif ty == 7:
            e.prev = e.st; e.st = 'KBLOCK'
        elif ty == 8:
            e.st = e.prev if e.prev else 'HOST'
        elif ty in (10, 12): e.st = 'RUN'
        elif ty in (11, 13): e.st = 'GCREST'
    return ents, wakes, stats

def replay(ents, wakes, ncore, group=None, skip=(), relwake=()):
    marks = {}
    syncs = collections.defaultdict(list); emits = {}; cc = collections.Counter(); ch = collections.Counter()
    # group: ent id -> group name; each group has ncore cores.  None: one group.
    wt = [None] * len(wakes)
    waiting = {}            # wid -> ent
    free = collections.defaultdict(lambda: ncore)
    q = collections.defaultdict(collections.deque)
    heap = []
    seq = 0
    pos = {}
    tnow = {}
    cpudone = []            # (finish time, dur)
    for i, e in ents.items():
        if i in skip or not e.steps:
            continue
        pos[i] = 0; tnow[i] = 0.0
        heapq.heappush(heap, (0.0, seq, i, 0)); seq += 1
    end = 0.0
    def g(i):
        return group(i) if group else 0
    while heap:
        t, _, i, rel = heapq.heappop(heap)
        e = ents[i]
        if rel:
            gi = g(i)
            if q[gi]:
                j, d = q[gi].popleft()
                cpudone.append((t + d, d, j))
                heapq.heappush(heap, (t + d, seq, j, 1)); seq += 1
            else:
                free[gi] += 1
        steps = e.steps
        p = pos[i]
        n = len(steps)
        while p < n:
            k, v = steps[p]
            if k == 'h':
                if v > 1e9: marks[(i, p)] = (t, cc[i], ch[i])
                t += v; p += 1; ch[i] += v
            elif k == 'e':
                wt[v] = t; p += 1; emits[v] = (i, t, cc[i], ch[i])
                j = waiting.pop(v, None)
                if j is not None:
                    heapq.heappush(heap, (max(t, tnow[j]), seq, j, 0)); seq += 1
            elif k == 'w':
                if wakes[v][1] in IGNW and v not in ABSW:
                    p += 1
                    continue
                if wakes[v][1] in relwake and v not in ABSW:
                    t += WDUR.get(v, 0.0); p += 1; ch[i] += WDUR.get(v, 0.0)
                    continue
                if wt[v] is None:
                    waiting[v] = i; tnow[i] = t
                    break
                if wt[v] >= t:
                    t = wt[v]
                    syncs[i].append((t, v, cc[i], ch[i]))
                p += 1
            else:   # cpu
                if heap and heap[0][0] < t:
                    heapq.heappush(heap, (t, seq, i, 0)); seq += 1
                    break
                gi = g(i)
                p += 1; cc[i] += v
                if free[gi] > 0:
                    free[gi] -= 1
                    cpudone.append((t + v, v, i))
                    heapq.heappush(heap, (t + v, seq, i, 1)); seq += 1
                else:
                    q[gi].append((i, v))
                break
        pos[i] = p
        tnow[i] = t
        if p >= n and t > end: end = t
    stuck = sum(1 for i in pos if pos[i] < len(ents[i].steps))
    replay.tnow = dict(tnow); replay.marks = marks; replay.syncs = syncs; replay.emits = emits
    return end, cpudone, stuck

def milestones(cpudone, fr=(0.5, 0.9, 0.99, 1.0)):
    cpudone.sort()
    tot = sum(x[1] for x in cpudone)
    out = []; acc = 0.0; k = 0
    for x in cpudone:
        t, d = x[0], x[1]
        acc += d
        while k < len(fr) and acc >= fr[k] * tot - 1e-6:
            out.append(t); k += 1
    while len(out) < len(fr): out.append(cpudone[-1][0] if cpudone else 0)
    return tot, out

def critical(i, T, C, H, tstop=0.0):
    import bisect
    cpu = collections.Counter(); host = collections.Counter(); other = collections.Counter()
    hops = 0
    while True:
        sy = replay.syncs.get(i, [])
        k = bisect.bisect_right([x[0] for x in sy], T) - 1
        if k < 0 or sy[k][0] < tstop:
            cpu[i] += C; host[i] += H
            break
        t, wid, c0, h0 = sy[k]
        cpu[i] += C - c0; host[i] += H - h0; other[i] += (T - t) - (C - c0) - (H - h0)
        i, T, C, H = replay.emits[wid]
        hops += 1
    return cpu, host, other, hops

def main():
    fn = sys.argv[1]
    ev, names, wall = load(fn)
    ents, wakes, stats = build(ev, 'conc')
    def lab(i):
        e = ents[i]
        if i == GCB: return 'gc'
        if i == GCI: return 'idlegc'
        return names.get(e.mods.most_common(1)[0][0], '?') if e.mods else 'prog'
    tick = {i for i, e in ents.items() if e.cpu < 2e6 and e.host > 0.4e9 and sum(1 for k, v in e.steps if k == 'e') >= 3}
    IGNW.update(tick)
    skip = {GCI}
    # the load: from jspage's open of the second page to its "shown"
    replay(ents, wakes, 1, None, skip)
    def loadwin():
        m = sorted((p, v) for (i, p), v in replay.marks.items() if i == 1)
        return m[1][1][0] + 1.5e9, m[2][1]
    print("  tickers not counted as causes: %s" % sorted(tick))
    def run(tag, k, grp=None):
        replay(ents, wakes, k, grp, skip)
        a, (b, C, H) = loadwin()
        print("  %-38s load %.2f s" % (tag, (b - a)/1e9))
        return a, b, C, H
    for k in (1, 2, 3, 4):
        run("%d core%s" % (k, "" if k == 1 else "s"), k)
    a, T, C, H = run("unlimited cores", 10**6)
    cpu, host, other, hops = critical(1, T, C, H, a)
    bl = collections.Counter()
    for i, v in cpu.items(): bl[lab(i)] += v
    hl = sum(v for i, v in host.items() if i != 1)
    print("    its critical path: %s; outside the VM %.2f" % (", ".join("%s %.2f" % (l, v/1e9) for l, v in bl.most_common(5) if v > 5e6), hl/1e9))
    script = {'Js', 'Jslex', 'Jsparse', 'Jscheck', 'Jsre'}
    run("2 VMs: scripts | rest", 1, lambda i: 's' if lab(i) in script else 'r')
    run("2 VMs: image decoders | rest", 1, lambda i: 'i' if lab(i) == 'RImagefile' else 'r')
    run("2 VMs: 9P servers | rest", 1, lambda i: 'f' if lab(i) in ('Styx', 'Webfs', 'Originfs', 'Webclient') else 'r')
    run("3 VMs: scripts | images | rest", 1, lambda i: 's' if lab(i) in script else ('i' if lab(i) == 'RImagefile' else 'r'))
main()
