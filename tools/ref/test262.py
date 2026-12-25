#!/usr/bin/env python3
"""test262.py - run test262 on Charon's JavaScript engine, and hold the line.

    tools/ref/test262.py run [-j N] [-o outdir] test262dir [dir...]
    tools/ref/test262.py gate [--update] outdir

run: every test of test/language, built-ins, annexB, staging and intl402
(or the directories given), by tests/js/t262.b, which has what is
expected of each and what is skipped: once to parse (language and annexB,
where the tests of early errors are) and once to run, each test in a
realm of its own.  N emulators share the directories.  outdir/fails.txt
has a line "mode test<TAB>why" for each failure and outdir/totals.txt
the counts.

gate: fails if a test fails that is not in the baseline,
tools/ref/baseline/test262-fails.txt.gz, or fewer were run.  --update
writes the baseline, with the change that earns it.
"""
import argparse, collections, gzip, os, re, shutil, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
BASE = os.path.join(HERE, 'baseline', 'test262-fails.txt.gz')
TOPS = ['language', 'built-ins', 'annexB', 'staging', 'intl402']


def emu():
    for p in ('emu/Linux/o.emu', 'emu/MacOSX/o.emu'):
        if os.path.exists(os.path.join(ROOT, p)):
            return os.path.join(ROOT, p)
    sys.exit('build the emulator first')


def pieces(d, most=600):
    """d as directories of no more than most tests each, and files in lots of 200"""
    n = sum(f.endswith('.js') for _, _, fs in os.walk(d) for f in fs)
    if n == 0:
        return []
    ents = sorted(os.listdir(d))
    subs = [os.path.join(d, e) for e in ents if os.path.isdir(os.path.join(d, e))]
    files = [os.path.join(d, e) for e in ents if e.endswith('.js') and '_FIXTURE' not in e]
    if n <= most and len(files) <= 200:
        return [(n, [d])]
    out = []
    for i in range(0, len(files), 200):
        out.append((len(files[i:i+200]), files[i:i+200]))
    for s in subs:
        out += pieces(s, most)
    return out


def run(a):
    t = os.path.abspath(a.dir)
    out = os.path.abspath(a.o)
    if not (t + '/').startswith(ROOT + '/') or not out.startswith(ROOT + '/'):
        sys.exit('test262 and outdir must be inside %s (emu reads them there)' % ROOT)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    inemu = lambda p: '/' + os.path.relpath(p, ROOT)
    jobs = []
    for top in a.dirs or TOPS:
        top = top.rstrip('/')
        for mode in ['run'] + (['parse'] if top.split('/')[0] in ('language', 'annexB') else []):
            # (parsing is quick: larger pieces)
            for n, ps in pieces(os.path.join(t, 'test', top), 600 if mode == 'run' else 4000):
                # property-escapes' tests go through all of Unicode, a second or more each
                w = 0.1 if mode != 'run' else 20 if '/property-escapes/' in ps[0] else 1
                jobs.append((n * w, mode, top, ps))
    jobs.sort(key=lambda j: -j[0])
    lock, tot, fails, broke = threading.Lock(), collections.defaultdict(lambda: [0, 0, 0]), [], []
    t0, left = time.time(), [len(jobs)]

    def once(mode, top, ps, tag, *flags):
        ff = os.path.join(out, 'f.' + tag)
        lf = os.path.join(out, 'l.' + tag)
        open(lf, 'w').writelines(inemu(x) + '\n' for x in ps)
        cmd = [emu(), '-c1', '-pheap=1024m', '-pmain=512m', '-r' + ROOT, '/dis/tests/js/t262.dis', '-f', inemu(ff)]
        if mode == 'run':
            cmd.append('-r')
        if top.startswith('intl402'):
            cmd.append('-I')	# with a page's Intl
        p = subprocess.Popen(cmd + list(flags) + ['@' + inemu(lf)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, errors='replace', start_new_session=True)
        timer = threading.Timer(900, p.kill)
        timer.start()
        text, m = [], None
        for l in p.stdout:	# (emu does not exit with its program)
            text.append(l)
            m = re.match(r'total (\d+) passed, (\d+) failed .*?(\d+) skipped', l)
            if m:
                break
        timer.cancel()
        p.kill()
        p.wait()
        got = []
        if os.path.exists(ff):
            for l in open(ff, encoding='utf-8', errors='replace'):
                x = re.match(r'(\S*/test/\S+\.js): (.*)', l)
                if x:
                    got.append('%s %s\t%s' % (mode, x.group(1)[x.group(1).index('/test/')+1:], x.group(2)[:300]))
            os.remove(ff)
        return m and [int(g) for g in m.groups()], got, ''.join(text[-12:])

    def work(k):
        while True:
            with lock:
                if not jobs:
                    return
                _, mode, top, ps = jobs.pop(0)
            for go in range(2):
                m, got, text = once(mode, top, ps, '%d' % k)
                if m:
                    break
            with lock:
                left[0] -= 1
                if m:
                    for i in range(3):
                        tot[mode + ' ' + top][i] += m[i]
                    fails.extend(got)
                else:
                    broke.append((mode, ps[0], text))
                if left[0] % 25 == 0:
                    print(' %d pieces left, %ds' % (left[0], time.time() - t0), flush=True)
    ths = [threading.Thread(target=work, args=(i,)) for i in range(a.j)]
    for th in ths:
        th.start()
    for th in ths:
        th.join()

    # a test that ran out of time, again with six times as long: what it
    # does, not how busy the machine was
    late = [l for l in fails if l.endswith('timed out')]

    def again(k):
        while True:
            with lock:
                if not late:
                    return
                l = late.pop(0)
            mode, _, t1 = l.partition('\t')[0].partition(' ')
            top = t1.split('/')[1]
            m, got, _ = once(mode, top, [os.path.join(t, t1)], '%d' % k, '-t', '60000')
            if m:
                with lock:
                    fails.remove(l)
                    fails.extend(got)
                    # (it is one test, counted as failed)
                    key = next(x for x in tot if x.split()[0] == mode and (t1[5:] + '/').startswith(x.split()[1] + '/'))
                    tot[key][0] += m[0]
                    tot[key][1] += m[1] - 1
    ths = [threading.Thread(target=again, args=(i,)) for i in range(a.j)]
    for th in ths:
        th.start()
    for th in ths:
        th.join()
    open(os.path.join(out, 'fails.txt'), 'w').writelines(l + '\n' for l in sorted(fails))
    with open(os.path.join(out, 'totals.txt'), 'w') as f:
        for k in sorted(tot):
            p, n, s = tot[k]
            l = '%-20s %6d passed %5d failed (%.2f%%) %5d skipped' % (k, p, n, 100.0 * p / max(1, p + n), s)
            f.write(l + '\n')
            print(l)
    for mode, p, text in broke:
        print('NOT FINISHED %s %s\n%s' % (mode, p, text))
    print('%ds' % (time.time() - t0))
    if broke:
        os.remove(os.path.join(out, 'totals.txt'))	# (no result to hold)
        sys.exit(1)


def load(lines):
    count, fails = {}, {}
    for l in lines:
        if l.startswith('#'):
            _, mode, top, n = l.split()
            count[mode + ' ' + top] = int(n)
        elif l.strip():
            k, _, why = l.rstrip('\n').partition('\t')
            fails[k] = why
    return count, fails


def gate(a):
    head = []
    for l in open(os.path.join(a.dir, 'totals.txt')):
        f = l.split()
        head.append('# %s %s %d\n' % (f[0], f[1], int(f[2]) + int(f[4])))
    lines = head + open(os.path.join(a.dir, 'fails.txt'), encoding='utf-8').readlines()
    if a.update:
        with open(BASE, 'wb') as g, gzip.GzipFile('', 'wb', 9, g, 0) as z:
            z.write(''.join(l.partition('\t')[0].rstrip('\n') + '\n' for l in lines).encode('utf-8'))
        print('baseline written: %d failures' % (len(lines) - len(head)))
        return
    count, now = load(lines)
    bcount, base = load(gzip.open(BASE, 'rt', encoding='utf-8'))
    bad = 0
    for k in sorted(now):
        if k not in base:
            bad = 1
            print('REGRESSION %s: %s' % (k, now[k]))
    for k, n in bcount.items():
        if count.get(k, 0) < n:
            bad = 1
            print('FEWER RUN %s: %d, the baseline %d' % (k, count.get(k, 0), n))
    print('test262: %d failures, the baseline %d; %d newly pass' % (len(now), len(base), len(set(base) - set(now))))
    sys.exit(bad)


ap = argparse.ArgumentParser()
sub = ap.add_subparsers(dest='what', required=True)
r = sub.add_parser('run')
r.add_argument('-j', type=int, default=os.cpu_count())
r.add_argument('-o', default=os.path.join(ROOT, 'tmp/test262-out'))
r.add_argument('dir')
r.add_argument('dirs', nargs='*')
g = sub.add_parser('gate')
g.add_argument('--update', action='store_true')
g.add_argument('dir')
a = ap.parse_args()
(run if a.what == 'run' else gate)(a)
