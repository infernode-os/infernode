#!/usr/bin/env python3
"""check.py -- the text pieces against answers Plan 9's own tools give.

Each file tests/host/pieces/*.cases holds cases:

    ## name
    $ sed 's/o/[&]/g' a
    !plan9 why this answer is not Plan 9's      (optional)
    [o]ne
    ...

The line after '$ ' is a command for the Inferno shell, run in a copy
of tests/host/pieces/data; what follows, to a blank line before the next '## ', is what it
must write on its standard output (add >[2=1] for the errors), byte for
byte.  <NL> in a command is a newline.  A last line '\\ no newline' says the output does not end in one.

The answers were made by Plan 9's tools (9base's, under rc, whose
quoting and redirection are the Inferno shell's), and with no '!plan9'
line a case's answer is still Plan 9's.  '!plan9' marks where InferNode
answers otherwise on purpose, and says why.

    check.py EMU            run every case in the emulator, compare
    check.py --ref P9BIN    the answers against Plan 9's tools in P9BIN:
                            unmarked cases must agree, marked ones differ
    check.py --update EMU   write what the emulator answers into the cases
    check.py --seed P9BIN   write what Plan 9's tools answer into them
"""
import os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..', '..'))


def parse(path):
    cases = []
    cur = None
    for line in open(path, encoding='utf-8', errors='surrogateescape').read().split('\n'):
        if line.startswith('## '):
            cur = {'name': line[3:], 'cmd': None, 'why': None, 'noref': False, 'out': [], 'file': os.path.basename(path)}
            cases.append(cur)
        elif cur is None:
            continue
        elif cur['cmd'] is None and line.startswith('$ '):
            cur['cmd'] = line[2:].replace('<NL>', '\n')
        elif cur['cmd'] is not None and not cur['out'] and cur['why'] is None and line.startswith('!plan9 '):
            cur['why'] = line[7:]
        elif cur['cmd'] is not None and not cur['out'] and cur['why'] is None and line.startswith('!inferno '):
            cur['why'] = line[9:]
            cur['noref'] = True
        elif cur['cmd'] is not None:
            cur['out'].append(line)
    for c in cases:
        out = c['out']
        # one blank line ends a case; any before it are output
        if out and out[-1] == '':
            out.pop()
        if out and out[-1] == '\\ no newline':
            c['want'] = '\n'.join(out[:-1])
        elif out:
            c['want'] = '\n'.join(out) + '\n'
        else:
            c['want'] = ''
        if c['cmd'] is None:
            sys.exit('%s: case %s has no command' % (c['file'], c['name']))
    return cases


def allcases():
    cases = []
    for f in sorted(os.listdir(HERE)):
        if f.endswith('.cases'):
            cases += parse(os.path.join(HERE, f))
    return cases


def script(cases, prefix):
    # each case in braces, its output to a file of its own: an output with
    # no last newline then joins nothing
    s = [prefix]
    for i, c in enumerate(cases):
        s.append('{ %s } > ../out/%d' % (c['cmd'], i))
    return '\n'.join(s) + '\n'


def scratch():
    os.makedirs(os.path.join(ROOT, 'tmp'), exist_ok=True)
    d = tempfile.mkdtemp(prefix='pieces_ref.', dir=os.path.join(ROOT, 'tmp'))
    shutil.copytree(os.path.join(HERE, 'data'), os.path.join(d, 'data'))
    os.mkdir(os.path.join(d, 'out'))
    return d


def collect(d, cases):
    got = []
    for i in range(len(cases)):
        p = os.path.join(d, 'out', str(i))
        got.append(open(p, encoding='utf-8', errors='surrogateescape').read() if os.path.exists(p) else None)
    return got


def runemu(emu, cases):
    d = scratch()
    rel = '/' + os.path.relpath(d, ROOT)
    open(os.path.join(d, 'run.sh'), 'w').write(script(cases, 'load std\ncd %s/data' % rel))
    args = [emu] + os.environ.get('EMUFLAGS', '-c0').split() + ['-r' + ROOT, 'sh', rel + '/run.sh']
    try:
        subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=int(os.environ.get('PIECES_TIMEOUT', '300')))
    except subprocess.TimeoutExpired:
        print('FAIL: the emulator did not finish the cases')
    got = collect(d, cases)
    shutil.rmtree(d)
    return got


def runref(bindir, cases):
    d = scratch()
    open(os.path.join(d, 'run.rc'), 'w').write(script(cases, 'cd %s/data' % d))
    env = dict(os.environ, PATH=bindir + ':/usr/bin:/bin')
    subprocess.run([os.path.join(bindir, 'rc'), os.path.join(d, 'run.rc')], env=env,
                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300)
    got = collect(d, cases)
    shutil.rmtree(d)
    return got


def show(s):
    if s is None:
        return '    (no output file: the command did not run)'
    return '\n'.join('    | ' + l for l in s.split('\n'))


def main():
    a = sys.argv[1:]
    cases = allcases()
    if a and a[0] in ('--update', '--seed'):
        # rewrite each case file with these answers, keeping its marks
        got = runemu(a[1], cases) if a[0] == '--update' else runref(a[1], cases)
        missing = [c['name'] for c, g in zip(cases, got) if g is None]
        if missing:
            sys.exit('not rewritten: no answer for %s (a command the shell could not parse?)' % ', '.join(missing[:5]))
        files = {}
        for c, g in zip(cases, got):
            files.setdefault(c['file'], []).append((c, g or ''))
        for f, cl in files.items():
            path = os.path.join(HERE, f)
            head = open(path, encoding='utf-8', errors='surrogateescape').read().split('\n## ')[0].rstrip('\n')
            out = [head, '']
            for c, g in cl:
                out.append('## ' + c['name'])
                out.append('$ ' + c['cmd'].replace('\n', '<NL>'))
                if c['why']:
                    out.append(('!inferno ' if c['noref'] else '!plan9 ') + c['why'])
                if g.endswith('\n'):
                    out.append(g[:-1])
                elif g:
                    out += [g, '\\ no newline']
                out.append('')
            open(path, 'w', encoding='utf-8', errors='surrogateescape').write('\n'.join(out))
        return 0
    if a and a[0] == '--ref':
        got = runref(a[1], cases)
        bad = 0
        for c, g in zip(cases, got):
            if c['noref']:
                continue
            same = g == c['want']
            if c['why'] is None and not same:
                bad += 1
                print('FAIL: %s/%s: the answer is not Plan 9\'s\n  plan 9:\n%s\n  answer:\n%s' % (c['file'], c['name'], show(g), show(c['want'])))
            elif c['why'] is not None and same:
                bad += 1
                print('FAIL: %s/%s: marked !plan9 but Plan 9 agrees' % (c['file'], c['name']))
        print('%d cases against Plan 9, %d marked as InferNode\'s own, %d with no Plan 9 tool to ask, %d wrong' %
              (len(cases), sum(1 for c in cases if c['why'] and not c['noref']), sum(1 for c in cases if c['noref']), bad))
        return 1 if bad else 0
    if len(a) != 1:
        sys.exit(__doc__)
    got = runemu(a[0], cases)
    bad = 0
    for c, g in zip(cases, got):
        if g == c['want']:
            print('PASS: %s/%s' % (c['file'], c['name']))
        else:
            bad += 1
            print('FAIL: %s/%s: %s\n  want:\n%s\n  got:\n%s' % (c['file'], c['name'], c['cmd'], show(c['want']), show(g)))
    print('%d cases, %d failed' % (len(cases), bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
