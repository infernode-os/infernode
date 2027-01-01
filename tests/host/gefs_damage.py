#!/usr/bin/env python3
#
# gefs_damage.py -- the cases of gefs_damage_test.sh, which says what they are.
#
#	gefs_damage.py root emu dir seed ncases
#
import collections, concurrent.futures, os, random, shutil, subprocess, sys

root, emu, top = sys.argv[1:4]
seed0, ncases = int(sys.argv[4]), int(sys.argv[5])
Blk = 16384
itop = '/' + os.path.basename(top)

SHIM = r'''
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static int ours(int fd)
{
	char l[64], p[4096];
	ssize_t n;
	snprintf(l, sizeof l, "/proc/self/fd/%d", fd);
	if((n = readlink(l, p, sizeof p - 1)) < 0)
		return 0;
	p[n] = 0;
	return n > 6 && strcmp(p+n-6, "/g.img") == 0;
}
static long long num(const char *s) { char *v = getenv(s); return v == NULL ? -1 : atoll(v); }
ssize_t pread64(int fd, void *b, size_t n, off64_t o)
{
	static ssize_t (*f)(int, void*, size_t, off64_t);
	long long bad = num("BADREAD");
	if(f == NULL) f = dlsym(RTLD_NEXT, "pread64");
	if(bad >= 0 && o < bad+16384 && o+(off64_t)n > bad && ours(fd)){ errno = EIO; return -1; }
	return f(fd, b, n, o);
}
ssize_t pread(int fd, void *b, size_t n, off_t o) { return pread64(fd, b, n, o); }
ssize_t pwrite64(int fd, const void *b, size_t n, off64_t o)
{
	static ssize_t (*f)(int, const void*, size_t, off64_t);
	static long long nw;
	long long bad = num("BADWRITE");
	if(f == NULL) f = dlsym(RTLD_NEXT, "pwrite64");
	if(bad >= 0 && ours(fd) && ++nw >= bad){
		if(getenv("SHORT") != NULL) return f(fd, b, n/4, o);
		errno = EIO;
		return -1;
	}
	return f(fd, b, n, o);
}
ssize_t pwrite(int fd, const void *b, size_t n, off_t o) { return pwrite64(fd, b, n, o); }
'''

def run(name, script, env={}):
    with open('%s/%s.sh' % (top, name), 'w') as f:
        f.write('load std\n' + script + '\n')
    # a script that fails is ended, and must not leave emu waiting
    cmd = 'sh %s/%s.sh; echo EMU^DONE; echo halt > /dev/sysctl' % (itop, name)
    try:
        r = subprocess.run([emu, '-c1', '-r' + root, '/dis/sh.dis', '-c', cmd], stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120, env=dict(os.environ, **env))
        return r.stdout.decode('utf8', 'replace')
    except subprocess.TimeoutExpired as e:
        return (e.stdout or b'').decode('utf8', 'replace') + '\nTIMEOUT\n'

def mount(d):
    return 'disk/gefs -M main:%s/m -M adm:%s/a %s/g.img\n' % (d, d, d)

# a good disk, with each kind of block, and what its files hold
rnd = random.Random(0)
files = {'f%d' % i: rnd.randbytes(rnd.choice([100, 20000, 300000, 1500000])) for i in range(40)}
os.makedirs(top + '/src')
for d in 'good/m', 'good/a':
    os.makedirs(top + '/' + d)
for k, v in files.items():
    with open('%s/src/%s' % (top, k), 'wb') as f:
        f.write(v)
good = top + '/good/g.img'
with open(good, 'wb') as f:
    f.truncate(160 << 20)
g = itop + '/good'
out = run('make', 'disk/gefs -r `{cat /dev/user} ' + g + '/g.img\n' + mount(g) + '''
mkdir %s/m/d; cp %s/src/f* %s/m/d
echo sync > %s/a/ctl; echo snap main s1 > %s/a/ctl
for(i in `{seq 1 300}) { echo $i > %s/m/d/s$i }
rm %s/m/d/s1*; cp %s/src/f3 %s/m/d/f3
echo halt > %s/a/ctl
disk/gefs -c %s/g.img''' % (g, itop, g, g, g, g, g, itop, g, g, g))
if '\nok\n' not in out:
    print('FAIL: gefs_damage: no good disk to begin with\n' + out[-2000:])
    sys.exit(1)
with open(good, 'rb') as f:
    img = f.read()
block = lambda i: img[i*Blk:(i+1)*Blk]
used = [i for i in range(len(img)//Blk) if block(i).count(0) != Blk]
kinds = {1: 'pivot', 2: 'leaf', 3: 'log', 4: 'dlist', 5: 'arena', 0x6765: 'super'}
by = collections.defaultdict(list)
for i in used:
    by[kinds.get(int.from_bytes(block(i)[:2], 'big'), 'data')].append(i)

how = ['flip', 'head', 'zero', 'swap']
shim = top + '/shim.so'
with open(top + '/shim.c', 'w') as f:
    f.write(SHIM)
if sys.platform == 'linux' and shutil.which('cc') and \
   subprocess.run(['cc', '-shared', '-fPIC', '-o', shim, top + '/shim.c', '-ldl']).returncode == 0:
    how += ['badread', 'badwrite', 'shortwrite']
else:
    print('gefs_damage: no shim here: reads and writes that fail are not tried')

def case(seed):
    r = random.Random(seed)
    h = how[seed % len(how)]
    k = r.choice(sorted(by))
    i = r.choice(by[k])
    b = bytearray(block(i))
    env = {}
    what = '%s of %s block %d' % (h, k, i)
    if h == 'flip':
        b[r.randrange(Blk)] ^= 1 << r.randrange(8)
    elif h == 'head':
        b[r.randrange(64)] ^= 1 << r.randrange(8)
    elif h == 'zero':
        b = bytearray(Blk)
    elif h == 'swap':
        b = bytearray(block(r.choice(used)))
    elif h == 'badread':
        env = {'LD_PRELOAD': shim, 'BADREAD': str(i*Blk)}
    else:
        n = r.randrange(1, 900)
        env = {'LD_PRELOAD': shim, 'BADWRITE': str(n)}
        if h == 'shortwrite':
            env['SHORT'] = '1'
        what = '%s from write %d on' % (h, n)
    d = '%s/c%d' % (top, seed)
    t = '%s/c%d' % (itop, seed)
    for x in 'm', 'a', 'o', 'p':
        os.makedirs(d + '/' + x)
    subprocess.run(['cp', good, d + '/g.img'], check=True)
    with open(d + '/g.img', 'r+b') as f:
        f.seek(i*Blk)
        f.write(b)
    read = 'for(f in `{seq 0 39}) { cp %s/m/d/f$f %s/%%s/f$f }\n' % (t, t)
    outs = {}
    outs['check'] = run('k%d' % seed, 'disk/gefs -c %s/g.img' % t, env)
    outs['use'] = run('u%d' % seed, mount(t) + read % 'o' +
        'cp %s/src/f* %s/m\necho sync > %s/a/ctl\necho halt > %s/a/ctl' % (itop, t, t, t), env)
    bad = []
    def compare(o):
        gone = 0
        for name, v in files.items():
            try:
                with open('%s/%s/%s' % (d, o, name), 'rb') as f:
                    got = f.read()
            except OSError:
                got = b''
            if v[:len(got)] != got:
                bad.append('wrong data in %s' % name)
            elif len(got) != len(v):
                gone += 1
        return gone
    gone = compare('o')
    # a disk that takes no writes may not be mounted at all: see it after
    if '\nok\n' in '\n' + outs['check'] and gone and not h.endswith('write'):
        bad.append('the check said ok, and %d files cannot be read' % gone)
    if h in ('badwrite', 'shortwrite'):
        # the disk works again: all that was synced is there
        outs['after'] = run('a%d' % seed, 'disk/gefs -c %s/g.img\n' % t + mount(t) + read % 'p' + 'echo halt > %s/a/ctl' % t)
        if '\nok\n' not in '\n' + outs['after']:
            bad.append('the check after is not ok')
        if compare('p'):
            bad.append('files that were synced are lost')
    for w, o in outs.items():
        if 'EMUDONE' not in o:
            bad.append(w + ' did not end')
        if 'Broken' in o:
            bad.append(w + ': the server broke')
    shutil.rmtree(d)
    seen = '\nok\n' not in '\n' + outs['check'] or gone or 'read only' in outs['use'] or 'i/o error' in outs['use']
    return seed, what, seen, bad, outs

fail = 0
with concurrent.futures.ThreadPoolExecutor(min(6, os.cpu_count() or 1)) as ex:
    for seed, what, seen, bad, outs in ex.map(case, range(seed0, seed0 + ncases)):
        if bad:
            fail = 1
            print('FAIL: gefs_damage: seed %d: %s: %s' % (seed, what, '; '.join(bad)))
            for w, o in outs.items():
                print('--- %s\n%s' % (w, '\n'.join([l for l in o.split('\n') if not l.startswith('\t')][-15:])))
        else:
            print('PASS: gefs_damage: seed %d: %s: %s' % (seed, what, 'seen' if seen else 'harmless'))
sys.exit(fail)
