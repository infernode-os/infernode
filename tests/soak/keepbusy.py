#!/usr/bin/env python3
"""
Keep every powered bench board soaking (docs/SOAK.md, "Keeping the boards busy").

    tests/soak/keepbusy.py [--boards pi5,pi4,zero] [--hours 12] [--profile normal]
                           [--dry] [--coord ~/bt-device-coord.md]

Run it on the bench host, where soak.py runs, from a timer (every 30 minutes
is enough). Each time it looks at every board in ~/pitools/boards and puts it
in one of five states:

  soaking      a soak.py for this board is running on this host
  held         the coordination file's latest line about the board says
               another session has it: left alone
  unreachable  no address, or the network console does not answer: the board
               is off or not plugged in, and nothing is started
  started      none of the above, so a soak was started on it now
  idle         as started, but --dry: what it would do

It never stops a soak, never takes a board another session holds, and never
writes a kernel. Before a soak it runs ~/soak/hooks/update BOARD when that is
executable: the place for the candidate-first kernel install (AGENTS.md,
"Installing a kernel on the board"). A failed update is reported, and the soak
runs on the kernel the board already has.

Per-board soak options, one board to a line, go in ~/soak/keepbusy.conf:

    pi5  --scratch fs=nvme0p3 --batteries
    pi4  --batteries

Every claim it makes is a line in the coordination file that names the board
and says keepbusy; a session that wants the board writes its own line (e.g.
"pi5 held by audio work") and stops the soak (its pid is in the claim). A
later line saying "pi5 free" hands it back.

Output: ~/soak/keepbusy/status.txt (one line per board, rewritten each time),
~/soak/keepbusy/<board>-<start>.log (the started soak's stdout), and the
claim lines.
"""
import argparse, importlib.util, os, re, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser('~')
PITOOLS = os.path.join(HOME, 'pitools')
SOAKHOME = os.path.join(HOME, 'soak')
KBHOME = os.path.join(SOAKHOME, 'keepbusy')
HOOK = os.path.join(SOAKHOME, 'hooks', 'update')
FREEWORDS = re.compile(r'\b(free|released|idle|available)\b', re.I)
MINE = 'keepbusy:'


def soakmod():
    """soak.py's BoardInfo, so the registry and boardip.py are read one way only"""
    spec = importlib.util.spec_from_file_location('soakrunner', os.path.join(HERE, 'soak.py'))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def boardnames():
    names = []
    for line in open(os.path.join(PITOOLS, 'boards')):
        f = line.split()
        if f and not f[0].startswith('#'):
            names.append(f[0])
    return names


def running(name):
    """pid and start of a soak.py --board NAME on this host, or None"""
    for d in os.listdir('/proc'):
        if not d.isdigit():
            continue
        try:
            argv = open('/proc/%s/cmdline' % d, 'rb').read().split(b'\0')
        except OSError:
            continue
        argv = [a.decode(errors='replace') for a in argv if a]
        if not any(os.path.basename(a) == 'soak.py' for a in argv):
            continue
        for i, a in enumerate(argv):
            if (a == '--board' and i + 1 < len(argv) and argv[i + 1] == name) or a == '--board=' + name:
                return int(d), time.strftime('%Y-%m-%d %H:%M', time.localtime(os.stat('/proc/' + d).st_mtime))
    return None


def holder(coord, name):
    """the coordination file's latest line naming the board, when it holds it for someone else"""
    if not os.path.exists(coord):
        return None
    last = None
    # "pi5" also matches "Pi 5", as people write it
    body = re.sub(r'(?<=[A-Za-z])(?=\d)', r'\\s?', re.escape(name))
    pat = re.compile(r'(?<![\w-])' + body + r'(?![\w-])', re.I)
    for line in open(coord, errors='replace'):
        if pat.search(line):
            last = line.strip()
    if last is None or MINE in last or FREEWORDS.search(last):
        return None
    return last


def answers(addr, timeout=5):
    if not addr:
        return False
    try:
        socket.create_connection((addr, 17010), timeout=timeout).close()
        return True
    except OSError:
        return False


def lastrun(name):
    """the board's newest ledger row: start, kernel sha1, hours, result"""
    led = os.path.join(SOAKHOME, 'ledger.tsv')
    if not os.path.exists(led):
        return None
    row = None
    for line in open(led):
        f = line.rstrip('\n').split('\t')
        if len(f) > 6 and f[1] == name:
            row = f
    return row and '%s kernel %s %sh %s' % (row[0], row[2][:8], row[4], row[6])


def extra(name):
    conf = os.path.join(SOAKHOME, 'keepbusy.conf')
    if os.path.exists(conf):
        for line in open(conf):
            f = line.split()
            if f and not f[0].startswith('#') and f[0] == name:
                return f[1:]
    return []


def claim(coord, text):
    with open(coord, 'a') as f:
        f.write('%s %s %s\n' % (time.strftime('%Y-%m-%d %H:%M %Z'), MINE, text))


def start(a, name):
    os.makedirs(KBHOME, exist_ok=True)
    note = ''
    if os.access(HOOK, os.X_OK):
        r = subprocess.run([HOOK, name], capture_output=True, text=True, timeout=1800)
        note = 'update ok' if r.returncode == 0 else 'update FAILED (%d), soaking the kernel it has' % r.returncode
        with open(os.path.join(KBHOME, name + '-update.log'), 'a') as f:
            f.write('%s exit %d\n%s%s\n' % (time.ctime(), r.returncode, r.stdout, r.stderr))
    argv = [sys.executable, os.path.join(HERE, 'soak.py'), '--board', name,
            '--hours', str(a.hours), '--profile', a.profile] + extra(name)
    log = os.path.join(KBHOME, '%s-%s.log' % (name, time.strftime('%Y%m%d-%H%M')))
    p = subprocess.Popen(argv, stdout=open(log, 'w'), stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, start_new_session=True)
    claim(a.coord, '%s soak started, pid %d, %g h %s%s (%s). To take the board: kill %d, then write your own line.'
          % (name, p.pid, a.hours, a.profile, ' ' + ' '.join(extra(name)) if extra(name) else '',
             note or 'no update hook', p.pid))
    return 'pid %d, log %s%s' % (p.pid, log, '; ' + note if note else '')


def main():
    p = argparse.ArgumentParser(description='keep every powered bench board soaking')
    p.add_argument('--boards', type=lambda s: s.split(','), default=None, help='default: every board in ~/pitools/boards')
    p.add_argument('--hours', type=float, default=12)
    p.add_argument('--profile', default='normal')
    p.add_argument('--coord', default=os.path.join(HOME, 'bt-device-coord.md'))
    p.add_argument('--dry', action='store_true', help='report only; start nothing and write no claim')
    a = p.parse_args()
    m = soakmod()
    out = []
    for name in a.boards or boardnames():
        r = running(name)
        last = lastrun(name) or 'no ledger row'
        if r:
            state = 'soaking   pid %d since %s' % r
        elif holder(a.coord, name):
            state = 'held      ' + holder(a.coord, name)[:120]
        else:
            try:
                addr = m.BoardInfo(name).addr
            except SystemExit as e:
                addr = None
            if not answers(addr):
                state = 'unreachable (%s)' % (addr or 'no address from boardip.py')
            elif a.dry:
                state = 'idle      at %s, would start a %g h %s soak' % (addr, a.hours, a.profile)
            else:
                state = 'started   ' + start(a, name)
        out.append('%-6s %s | last: %s' % (name, state, last))
    text = time.strftime('%Y-%m-%d %H:%M %Z') + '\n' + '\n'.join(out) + '\n'
    if not a.dry:
        os.makedirs(KBHOME, exist_ok=True)
        open(os.path.join(KBHOME, 'status.txt'), 'w').write(text)
    print(text, end='')


if __name__ == '__main__':
    main()
