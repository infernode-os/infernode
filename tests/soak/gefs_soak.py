#!/usr/bin/env python3
#
# gefs_soak.py -- disk/gefs for hours, in the host's emulator: for what
# the tests in tests/host are too short to find. The boards' soak
# (soak.py) has a light gefs load beside everything else; this is gefs
# alone, worked hard.
#
#	gefs_soak.py --hours 12 --dir /dev/shm/gefssoak --log ~/soak/gefs-host
#
# A stretch is one server's life, --stretch minutes. In it, at once:
#	3 clients	each writes, reads back and removes files of its own
#	churn	one file overwritten in place, and compared
#	snaps	a snapshot taken, its file compared after the file has
#		changed, and deleted; the automatic ones go on as well
#	fill	the disk filled until it refuses, and emptied
#	check	the file system checked while in use
# It ends with a halt, or, every other time, with the emulator killed.
# Then the disk must check offline, and files kept since the start be
# whole. Any failure stops the soak, with the disk as it was.
#
# log: one line a stretch in soak.log; summary.txt; each stretch's output.
#
import argparse, os, re, shutil, signal, subprocess, sys, time

ap = argparse.ArgumentParser()
ap.add_argument('--hours', type=float, default=1)
ap.add_argument('--stretch', type=float, default=30, help='minutes')
ap.add_argument('--dir', required=True, help='for the disk: a tmpfs wears nothing out')
ap.add_argument('--log', required=True)
ap.add_argument('--size', default='1G')
ap.add_argument('--gefs', default='disk/gefs')
a = ap.parse_args()
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
emu = root + '/emu/%s/o.emu' % ('MacOSX' if sys.platform == 'darwin' else 'Linux')
d = os.path.abspath(a.dir)
if os.path.exists(d):
    sys.exit('%s is there already: see what it is, and remove it' % d)
os.makedirs(a.log, exist_ok=True)
for x in 'm', 'a', 'd', 'src':
    os.makedirs(d + '/' + x)
for n, size in ('s', 8192), ('m', 700001), ('l', 9000000), ('k', 3000000):
    with open('%s/src/%s' % (d, n), 'wb') as f:
        f.write(os.urandom(size))
subprocess.run(['truncate', '-s', a.size, d + '/g.img'], check=True)
logf = open(a.log + '/soak.log', 'a', buffering=1)

def log(s):
    s = time.strftime('%Y-%m-%d %H:%M:%S ') + s
    print(s, flush=True)
    logf.write(s + '\n')

PRE = '''load std; load expr
bind -c '#U*%s' /mnt
w=/mnt
gefs=%s
fn mnt { $gefs -M main:$w/m -M adm:$w/a -M dump:$w/d $w/g.img }
fn bad { echo SOAKFAIL $*; echo $* > $w/stop }
fn going { ! ftest -e $w/stop }
''' % (d, a.gefs)
LIVE = PRE + r'''
mnt
cmp $w/src/k $w/m/keep/k || bad keep at mount
fn client {
	# by name: in a block that || runs, $1 is the block's own, and null
	id=$1; c=$w/m/c$id; n=0
	while {going} {
		if {mkdir $c >[2] $w/e$id} {
		ok=1
		for(i in `{seq 1 60}) { cp $w/src/s $c/s$i >[2] $w/e$id || { grep -s 'full' $w/e$id || ok=0 } }
		~ $ok 1 || bad client $id write `{cat $w/e$id}
		if {cp $w/src/m $c/m >[2] $w/e$id} { cmp $w/src/m $c/m || bad client $id compare m } { grep -s full $w/e$id || bad client $id write m `{cat $w/e$id} }
		for(i in `{seq 1 60}) { if {ftest -s $c/s$i} { cmp $w/src/s $c/s$i || bad client $id compare $i } }
		rm -r $c >[2] $w/e$id || { grep -s full $w/e$id || bad client $id remove `{cat $w/e$id} }
		} { if {ftest -d $c} {rm -r $c >[2] $w/e$id} { grep -s full $w/e$id || bad client $id mkdir `{cat $w/e$id} }; sleep 1 }
		n=${expr $n 1 +}; echo $n > $w/n.$id
	}
}
fn churn {
	n=0
	while {going} {
		if {cp $w/src/l $w/m/over >[2] $w/eo} { cmp $w/src/l $w/m/over || bad churn compare } { grep -s full $w/eo || bad churn write `{cat $w/eo} }
		n=${expr $n 1 +}; echo $n > $w/n.churn; sleep 1
	}
}
fn snaps {
	n=0
	while {going} {
		s=soak$n
		if {echo before $n > $w/m/snapf} {
			if {echo snap main $s > $w/a/ctl} {
				echo after > $w/m/snapf; sleep 3
				~ `{sed 's/ .*//' $w/d/$s/snapf} before || bad snapshot changed
				cmp $w/src/k $w/d/$s/keep/k || bad snapshot keep
				echo delsnap $s > $w/a/ctl || bad delsnap
			} {}
		} {}
		n=${expr $n 1 +}; echo $n > $w/n.snaps; sleep 5
	}
}
fn fill {
	n=0
	while {going} {
		sleep 60; full=0
		for(i in `{seq 1 140}) { if {and {~ $full 0} {going}} { if {! cp $w/src/l $w/m/fill.$i >[2] $w/ef} { full=1; grep -s full $w/ef || bad fill `{cat $w/ef} } } }
		sleep 7
		rm -f $w/m/fill.* >[2] $w/ef || { grep -s full $w/ef || bad fill remove `{cat $w/ef} }
		~ $full 1 && { n=${expr $n 1 +}; echo $n > $w/n.full }
	}
}
fn checks {
	n=0
	while {going} { sleep 45; echo check > $w/a/ctl || bad check; n=${expr $n 1 +}; echo $n > $w/n.check }
}
client 1 & client 2 & client 3 & churn & snaps & fill & checks &
while {going} { sleep 5; cat /dev/memory > $w/mem; date > $w/beat }
sleep 75
echo halt > $w/a/ctl; echo HALTED $status
echo halt > /dev/sysctl
'''

# seconds within which each must have done another turn
LIMITS = {'1': 300, '2': 300, '3': 300, 'churn': 300, 'snaps': 300, 'check': 300, 'full': 600}

def script(name, s):
    with open('%s/%s.sh' % (d, name), 'w') as f:
        f.write(s)
    return [emu, '-c1', '-r' + root, '/dis/sh.dis', '-c', "sh '#U*%s/%s.sh'; echo ENDED; echo halt > /dev/sysctl" % (d, name)]

def once(name, s, t=600):
    try:
        return subprocess.run(script(name, PRE + s), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=t).stdout.decode('utf8', 'replace')
    except subprocess.TimeoutExpired as e:
        return (e.stdout or b'').decode('utf8', 'replace') + '\nTIMEOUT'

tot, t0, n, fail = {}, time.time(), 0, None
out = once('ream', "$gefs -r `{cat /dev/user} $w/g.img\nmnt\nmkdir $w/m/keep; cp $w/src/k $w/m/keep/k\necho retain main 10@m 2@h > $w/a/ctl\necho halt > $w/a/ctl\n$gefs -c $w/g.img\n")
if '\nok\n' not in out:
    sys.exit('no disk to begin with:\n' + out)
log('gefs soak: %s h, stretches of %s min, %s disk in %s' % (a.hours, a.stretch, a.size, d))
signal.signal(signal.SIGTERM, lambda *x: sys.exit('stopped'))
p = None
try:
    while not fail and time.time() - t0 < a.hours*3600:
        n += 1
        for f in os.listdir(d):
            if f.startswith('n.') or f in ('stop', 'beat'):
                os.unlink(d + '/' + f)
        kill = n % 2 == 0
        oname = '%s/stretch-%03d.out' % (a.log, n)
        rss = []
        with open(oname, 'wb') as o:
            p = subprocess.Popen(script('live', LIVE), stdin=subprocess.DEVNULL, stdout=o, stderr=subprocess.STDOUT, start_new_session=True)
            end = time.time() + a.stretch*60
            while time.time() < end and not os.path.exists(d + '/stop'):
                time.sleep(5)
                if p.poll() is not None:
                    fail = 'the emulator ended by itself'
                    break
                try:
                    rss.append(int(re.search(r'VmRSS:\s+(\d+)', open('/proc/%d/status' % p.pid).read())[1])//1024)
                    # each counts its turns in a file, n.NAME
                    for k, most in LIMITS.items():
                        f = d + '/n.' + k
                        at = os.path.getmtime(f) if os.path.exists(f) else 0
                        if time.time() - max(at, end - a.stretch*60) > most:
                            fail = '%s has done nothing for %d minutes' % (k, most/60)
                    if fail:
                        break
                    if time.time() - os.path.getmtime(d + '/beat') > 300:
                        fail = 'stuck: no sign of life for five minutes'
                        break
                except (OSError, TypeError):
                    pass
            if not fail:
                if kill and not os.path.exists(d + '/stop'):
                    os.killpg(p.pid, signal.SIGKILL)
                else:
                    open(d + '/stop', 'a').close()
                try:
                    p.wait(300)
                except subprocess.TimeoutExpired:
                    fail = 'did not stop'
        text = open(oname, errors='replace').read()
        m = re.search(r'SOAKFAIL.*', text)
        if m:
            fail = m[0]
        elif re.search(r'Broken|double alloc|assert failed|corrupted|read only', text):
            fail = re.search(r'.*(Broken|double alloc|assert failed|corrupted|read only).*', text)[0]
        elif not kill and not fail and 'HALTED \n' not in text:
            fail = 'no clean halt'
        if p.poll() is None:
            os.killpg(p.pid, signal.SIGKILL)
        c = {}
        for f in os.listdir(d):
            if f.startswith('n.'):
                try:
                    c[f[2:]] = int(open(d + '/' + f).read() or 0)
                except ValueError:
                    pass
        for k, v in c.items():
            tot[k] = tot.get(k, 0) + v
        out = once('check', '$gefs -c $w/g.img\n')
        if '\nok\n' not in out:
            fail = (fail or '') + ' the offline check is not ok'
            open(a.log + '/check-%03d.out' % n, 'w').write(out)
        log('stretch %d %s: %s; rss %s MB%s' % (n, 'killed' if kill else 'halted', ' '.join('%s=%d' % x for x in sorted(c.items())),
            '%d..%d, last %d' % (min(rss), max(rss), rss[-1]) if rss else '?', '; FAIL: ' + fail if fail else ''))
finally:
    if p is not None and p.poll() is None:
        os.killpg(p.pid, signal.SIGKILL)
    s = '%s after %.1f h, %d stretches: %s' % ('FAIL: ' + fail if fail else 'PASS', (time.time()-t0)/3600, n, ' '.join('%s=%d' % x for x in sorted(tot.items())))
    log(s)
    with open(a.log + '/summary.txt', 'w') as f:
        f.write(s + '\n')
    if not fail:
        shutil.rmtree(d)
sys.exit(1 if fail else 0)
