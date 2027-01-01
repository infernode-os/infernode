#!/usr/bin/env python3
#
# gefs_9front.py -- disk/gefs and 9front's gefs read and write each
# other's disks. Run by hand, not in CI: it boots 9front in qemu.
#
#	gefs_9front.py 9front.iso [workdir]
#
# The iso is the amd64 one of https://9front.org/iso/, unpacked. Needs
# qemu-system-x86_64 and a built tree; about two minutes without kvm.
#
#	1	InferNode makes disk A: files, a snapshot, a fork, users
#	2	9front checks A, and reads every file of its main tree, its
#		snapshot and its fork; changes it, snapshots it, deletes the
#		old snapshot; and makes a disk C of its own
#	3	InferNode checks both, reads what 9front wrote, and changes both
#	4	9front checks both again, and reads what InferNode wrote
# Each side's files are compared by the SHA-1s the other made.
#
import codecs, hashlib, os, random, re, shutil, signal, socket, struct, subprocess, sys, tempfile, time

# qemu goes too when this is stopped
signal.signal(signal.SIGTERM, lambda *x: sys.exit('stopped'))
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
emu = root + '/emu/%s/o.emu' % ('MacOSX' if sys.platform == 'darwin' else 'Linux')
if len(sys.argv) < 2:
    sys.exit('usage: gefs_9front.py 9front.iso [workdir]')
iso = os.path.abspath(sys.argv[1])
os.makedirs(root + '/tmp', exist_ok=True)
W = tempfile.mkdtemp(prefix='gefs9.', dir=sys.argv[2] if len(sys.argv) > 2 else root + '/tmp')
fails = 0

def check(ok, what, detail=''):
    global fails
    print('%s: gefs_9front: %s' % ('PASS' if ok else 'FAIL', what), flush=True)
    if not ok:
        fails += 1
        print(detail)

def isofile(path):
    with open(iso, 'rb') as f:
        def rd(l, n):
            f.seek(l*2048)
            return f.read(n)
        r = rd(16, 2048)[156:190]
        for c in path.split('/'):
            l, n = struct.unpack_from('<I', r, 2)[0], struct.unpack_from('<I', r, 10)[0]
            d, i, r = rd(l, n), 0, None
            while i < n:
                k = d[i]
                if k == 0:
                    i = (i//2048 + 1)*2048
                    continue
                e = d[i:i+k]
                if e[33:33+e[32]].decode('latin1').split(';')[0].upper() == c.upper():
                    r = e
                    break
                i += k
            if r is None:
                sys.exit('%s: no %s' % (iso, path))
        return rd(struct.unpack_from('<I', r, 2)[0], struct.unpack_from('<I', r, 10)[0])

# 9front on its serial console: the lines of an rc script, and what came back
def nine(lines, limit=240):
    s = W + '/ser'
    if os.path.exists(s):
        os.unlink(s)
    q = subprocess.Popen(['qemu-system-x86_64', '-accel', 'kvm', '-accel', 'tcg,thread=multi', '-cpu', 'max', '-m', '1536', '-smp', '2', '-M', 'pc',
        '-nodefaults', '-display', 'none', '-vga', 'none', '-net', 'none', '-kernel', W + '/9pc64', '-initrd', W + '/plan9.ini',
        '-drive', 'file=%s/a.img,format=raw,if=ide,index=0' % W, '-drive', 'file=%s/c.img,format=raw,if=ide,index=1' % W,
        '-drive', 'file=%s,format=raw,if=ide,index=2,media=cdrom,readonly=on' % iso,
        '-serial', 'unix:%s,server=on,wait=off' % s], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    end = time.time() + limit
    dec = codecs.getincrementaldecoder('utf8')('replace')
    out = ['']
    try:
        while True:
            try:
                c = socket.socket(socket.AF_UNIX)
                c.connect(s)
                break
            except OSError:
                time.sleep(.2)
                if q.poll() is not None or time.time() > end:
                    sys.exit('qemu did not start')
        c.settimeout(1)
        def until(pat, frm):
            while not re.search(pat, out[0][frm:]):
                if time.time() > end:
                    print(out[0][-3000:])
                    sys.exit('9front: no answer in time')
                try:
                    d = c.recv(65536)
                except socket.timeout:
                    continue
                if not d:
                    sys.exit('9front ended')
                out[0] += dec.decode(d).replace('\r', '').replace('\0', '')
                with open(W + '/9front.log', 'w') as f:
                    f.write(out[0])
        until(r'(?m)^% ?$', 0)
        for i, l in enumerate(lines):
            at = len(out[0])
            # said twice, as the kernel or gefs may print in the middle of one
            b = ('%s; echo; echo done^%d^.; echo done^%d^.\n' % (l, i, i)).encode()
            for k in range(0, len(b), 60):
                c.sendall(b[k:k+60])
                time.sleep(.02)
            until(r'done%d\.' % i, at)
    finally:
        q.terminate()
        q.wait()
    return out[0]

def inferno(script, t=300):
    with open(W + '/s.sh', 'w') as f:
        f.write("load std\nbind -c '#U*%s' /mnt\nw=/mnt\n" % W + script)
    r = subprocess.run([emu, '-c1', '-r' + root, '/dis/sh.dis', '-c', "sh '#U*%s/s.sh'; echo halt > /dev/sysctl" % W],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=t)
    return r.stdout.decode('utf8', 'replace')

def sums(out, tag):
    m = re.search(r'(?m)^%s\n(.*?)^ENDSUMS' % tag, out, re.S)
    return {l.split(None, 1)[1].removeprefix('./'): l.split()[0] for l in m[1].split('\n') if re.match(r'[0-9a-f]{40}\s', l)} if m else {}

def hostsums(d):
    r = {}
    for b, _, fs in os.walk(d):
        for f in fs:
            p = os.path.join(b, f)
            with open(p, 'rb') as x:
                r[os.path.relpath(p, d)] = hashlib.sha1(x.read()).hexdigest()
    return r

def same(got, want, what):
    bad = sorted(k for k in set(got) | set(want) if got.get(k) != want.get(k))
    check(want and not bad, '%s: %d files' % (what, len(want)), 'differ: %s' % bad[:10])

with open(W + '/9pc64', 'wb') as f:
    f.write(isofile('amd64/9pc64'))
with open(W + '/plan9.ini', 'w') as f:
    f.write('console=0\n*acpi=1\nuser=glenda\nnobootprompt=local!/dev/sdD0/data\ninit=/amd64/init -tm\nmouseport=\nservice=terminal\n')
for x in 'src/d/deep/er', 'src/many', 'am', 'aa', 'ad', 'cm', 'ca', 'cd', 'out':
    os.makedirs(W + '/' + x)
r = random.Random(9)
files = {'empty': b'', 'one': b'x', 'blk': r.randbytes(16384), 'blk1': r.randbytes(16385), 'mid': r.randbytes(700001), 'big': r.randbytes(60000000),
    'd/deep/er/leaf': b'deep\n', 'd/a-name-that-is-rather-longer-than-kfs-would-take-in-its-day.text': b'long\n', 'd/\u03b2\u03b5-tree': b'utf\n'}
for i in range(600):
    files['many/f%d' % i] = b'file %d\n' % i * (i % 40 + 1)
for n, b in files.items():
    with open(W + '/src/' + n, 'wb') as f:
        f.write(b)
for x in 'a', 'c':
    with open('%s/%s.img' % (W, x), 'wb') as f:
        f.truncate(512 << 20)
src = hostsums(W + '/src')

# 1
out = inferno(r'''
me=`{cat /dev/user}
disk/gefs -r $me $w/a.img
disk/gefs -M main:$w/am -M adm:$w/aa $w/a.img
{echo '-1:adm::'^$me^',glenda'; echo '0:none::'; echo '1:'^$me^':'^$me^':'; echo '2:glenda:glenda:'} > $w/aa/users
echo users > $w/aa/ctl
cp $w/src/big $w/am/gone; cp -r $w/src $w/am/src
chmod 777 $w/am $w/am/src $w/am/src/d
echo snap main before > $w/aa/ctl
echo changed since the snapshot > $w/am/src/one
rm $w/am/gone; rm $w/am/src/many/f1??
echo fork main side > $w/aa/ctl
echo halt > $w/aa/ctl; echo HALT $status
disk/gefs -c $w/a.img
''')
check('\nok\n' in out and '\nHALT \n' in out and not re.search('cannot|error|denied', out), 'InferNode makes disk A', out[-2000:])
live = {k: v for k, v in src.items() if not re.fullmatch(r'many/f1..', k)}
live['one'] = hashlib.sha1(b'changed since the snapshot\n').hexdigest()
me = re.search(r'1:([^:]+):', inferno('echo 1:`{cat /dev/user}^:\n'))[1].strip()

FN = ["bind -a '#S' /dev; ramfs", "fn sums { echo; echo $1; if(cd $2) walk -f . | sort | xargs sha1sum; echo ENDSUMS; cd / }",
    "fn ck { gefs -c -f $1 >/tmp/ck >[2=1]; echo; echo CHECK $2 `{tail -1 /tmp/ck} }", "fn stop { sleep 6; echo halt >> /srv/$1.cmd; sleep 4 }"]
# 2
o = nine(FN + ['ck /dev/sdC0/data A1', 'gefs -A -f /dev/sdC0/data >[2]/dev/null; sleep 1',
    'mount -c /srv/gefs /n/g main; mount -c /srv/gefs /n/side side; mount /srv/gefs /n/adm adm; mount /srv/gefs /n/dump dump',
    'sums MAIN /n/g/src', 'sums SNAP /n/dump/before/src', 'sums SIDE /n/side/src',
    'mkdir /n/g/nine; dd -if /dev/zero -of /n/g/nine/zero -bs 32k -count 800 >[2]/dev/null; cp /amd64/9pc64 /n/g/nine/kernel; cp /sys/src/cmd/gefs/*.c /n/g/nine',
    'echo snap main nsnap > /n/adm/ctl; sleep 1', 'rm /n/g/nine/zero; echo after > /n/g/nine/fs.c; mv /n/g/src/blk /n/g/src/moved; echo fromnine > /n/side/sidefile',
    'echo delsnap before > /n/adm/ctl', 'sums ANINE /n/g/nine', 'sums ASNAP /n/dump/nsnap/nine', 'stop gefs', 'ck /dev/sdC0/data A2',
    'gefs -r glenda -f /dev/sdC1/data >[2]/dev/null; gefs -A -n cfs -f /dev/sdC1/data >[2]/dev/null; sleep 1',
    'mount -c /srv/cfs /n/c main; mount /srv/cfs /n/cadm adm; mount /srv/cfs /n/cdump dump',
    "{echo '-1:adm::glenda,%s'; echo 0:none::; echo 1:glenda:glenda:; echo '3:%s:%s:'} > /tmp/u; cp /tmp/u /n/cadm/users; echo users > /n/cadm/ctl" % (me, me, me),
    'chmod 777 /n/c; cp /amd64/9pc64 /n/c/kernel; mkdir /n/c/src; cp /sys/src/cmd/*.c /n/c/src; chmod 777 /n/c/src', "echo x > '/n/c/src/\u03b2\u03b5 tree'",
    'echo snap main csnap > /n/cadm/ctl; sleep 1; rm /n/c/src/a*.c; echo changed > /n/c/src/cat.c; echo fork main cfork > /n/cadm/ctl',
    'sums CMAIN /n/c', 'sums CSNAP /n/cdump/csnap', 'stop cfs', 'ck /dev/sdC1/data C1'])
check('\nCHECK A1 ok\n' in o, "9front's check of A, as InferNode made it")
same(sums(o, 'SNAP'), src, "9front reads A's snapshot")
same(sums(o, 'MAIN'), live, "9front reads A's main tree")
same(sums(o, 'SIDE'), live, "9front reads A's fork")
check('\nCHECK A2 ok\n' in o, "9front's check of A, which it has changed")
check('\nCHECK C1 ok\n' in o, "9front's check of C, its own")

# 3
out = inferno(r'''
echo CHECKA `{disk/gefs -c $w/a.img >[2=1] | sed -n '$p'}
echo CHECKC `{disk/gefs -c $w/c.img >[2=1] | sed -n '$p'}
disk/gefs -M main:$w/am -M adm:$w/aa -M dump:$w/ad $w/a.img
disk/gefs -M main:$w/cm -M adm:$w/ca -M dump:$w/cd $w/c.img
mkdir $w/out/a $w/out/c
cp -r $w/am/nine $w/out/a/main; cp -r $w/ad/nsnap/nine $w/out/a/snap
cp -r $w/cm $w/out/c/main; cp -r $w/cd/csnap $w/out/c/snap
cat $w/ad/side/sidefile
cp $w/src/big $w/cm/src/big; cp $w/src/big $w/am/src/big2
for(i in `{seq 1 200}) { echo inferno $i > $w/cm/src/i$i; echo inferno $i > $w/am/src/i$i }
rm $w/cm/src/i1??
echo snap main isnap > $w/ca/ctl; echo snap main isnap > $w/aa/ctl
echo delsnap csnap > $w/ca/ctl; cp $w/src/mid $w/cm/src/big
echo halt > $w/aa/ctl; echo halt > $w/ca/ctl
echo AGAINA `{disk/gefs -c $w/a.img >[2=1] | sed -n '$p'}
echo AGAINC `{disk/gefs -c $w/c.img >[2=1] | sed -n '$p'}
''')
for t, what in ('CHECKA', "InferNode's check of A, changed by 9front"), ('CHECKC', "InferNode's check of C, made by 9front"), ('fromnine', "InferNode reads 9front's file in the fork"), \
        ('AGAINA', "InferNode's check of A, changed again"), ('AGAINC', "InferNode's check of C, changed"):
    check(('\n%s\n' % (t if t == 'fromnine' else t + ' ok')) in '\n' + out, what, out[-1500:])
for t, p, what in ('ANINE', 'a/main', "A's main tree"), ('ASNAP', 'a/snap', "A's snapshot"), ('CMAIN', 'c/main', "C's main tree"), ('CSNAP', 'c/snap', "C's snapshot"):
    same(hostsums(W + '/out/' + p), sums(o, t), 'InferNode reads what 9front wrote, ' + what)

# 4
o = nine(FN + ['ck /dev/sdC0/data A3', 'ck /dev/sdC1/data C3', 'gefs -A -f /dev/sdC0/data >[2]/dev/null; gefs -A -n cfs -f /dev/sdC1/data >[2]/dev/null; sleep 1',
    'mount /srv/gefs /n/g main; mount /srv/cfs /n/c main; mount /srv/cfs /n/cdump dump',
    'echo; echo LAST; sha1sum /n/g/src/big2 /n/cdump/isnap/src/big /n/c/src/big; echo ENDSUMS', 'echo; cat /n/c/src/i77 /n/g/src/i177; ls /n/c/src/i[0-9]* | wc -l'])
check('\nCHECK A3 ok\n' in o and '\nCHECK C3 ok\n' in o, "9front's check of both, changed by InferNode")
s = sums(o, 'LAST')
check(s == {'/n/g/src/big2': src['big'], '/n/cdump/isnap/src/big': src['big'], '/n/c/src/big': src['mid']}, 'and it reads what InferNode wrote, the snapshot too', s)
check(re.search(r'inferno 77\ninferno 177\n\s*100\n', o), 'small files, and a hundred removed', o[-600:])
if fails:
    print('the disks are left in', W)
else:
    shutil.rmtree(W)
sys.exit(1 if fails else 0)
