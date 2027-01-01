#!/usr/bin/env python3
"""
One soak for every Raspberry Pi (docs/SOAK.md).

    tests/soak/soak.py --board pi3 --hours 2 [--vmstress] [--flood] [--batteries]
                       [--serial-only] [--loads a,b,...] [--skip a,b,...]

The board is found by name in ~/pitools/boards (MAC -> address through
boardip.py, serial port by its by-path name). It is driven over the network
console when it has one, else over serial; the serial capture (sercap.py) is
read whenever a cable is attached, because a panic is only seen there.

Every load in LOADS declares what it needs. The board and this host are
probed at the start and again every sample; a load whose resource is missing
is SKIPPED with the reason, one whose resource goes away is LOST, and the run
goes on either way. Board-side loops run under one held session, write ticks
and a fail-<n> file per failure in /tmp/soak/<load>/, and stop when
/tmp/soak/run is removed; every failure is fetched to the run directory and
removed from the board, so none is overwritten.

Output: ~/soak/runs/<board>-<start>-<kernel>/ (soak.log, samples.tsv,
memtags/, fails/, summary.txt), and one row in ~/soak/ledger.tsv.
"""
import argparse, errno, fcntl, glob, hashlib, json, os, re, signal, socket, shutil, subprocess, sys, threading, time

HOME = os.path.expanduser('~')
PITOOLS = os.path.join(HOME, 'pitools')
SOAKHOME = os.path.join(HOME, 'soak')
CAPTURE = '/mnt/orin-ssd/pdfinn/infernode-captures'
JETSON_IF = 'eno1'
ACCEPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'acceptance')

# ---------------------------------------------------------------- utilities

def now():
    return time.strftime('%Y-%m-%d %H:%M:%S')

def rcq(s):
    """quote for the Inferno shell"""
    return "'" + s.replace("'", "''") + "'"

def jetson_addr():
    out = subprocess.run(['ip', '-4', '-o', 'addr', 'show', JETSON_IF], capture_output=True, text=True).stdout
    m = re.search(r'inet (\d+\.\d+\.\d+\.\d+)', out)
    return m.group(1) if m else None

class Log:
    def __init__(self, path):
        self.f = open(path, 'a', buffering=1); self.lk = threading.Lock()
    def __call__(self, s):
        line = '%s %s' % (now(), s)
        with self.lk:
            self.f.write(line + '\n')
        print(line, flush=True)

# ---------------------------------------------------------------- the board

class BoardInfo:
    def __init__(self, name):
        self.name = name; self.mac = self.bdaddr = self.port = None
        for line in open(os.path.join(PITOOLS, 'boards')):
            f = line.split()
            if f and not f[0].startswith('#') and f[0] == name:
                self.mac = f[1].lower()
                self.bdaddr = None if f[2] == '-' else f[2].lower()
                self.port = None if len(f) < 4 or f[3] == '-' else '/dev/serial/by-path/' + f[3]
        if self.mac is None:
            sys.exit('soak: no board %r in ~/pitools/boards' % name)
        env = dict(os.environ, PIBOARD=name)
        self.addr = subprocess.run(['python3', os.path.join(PITOOLS, 'boardip.py')], capture_output=True,
                                   text=True, env=env).stdout.strip() or None
        self.capdir = CAPTURE + '/serial' + ('' if name == 'pi3' else '-' + name)

    def capturing(self):
        """sercap.py running for this board (it owns the serial read side)"""
        for p in glob.glob('/proc/[0-9]*/environ'):
            try:
                env = open(p, 'rb').read().split(b'\0')
                cmd = open(p.replace('environ', 'cmdline'), 'rb').read()
            except OSError:
                continue
            if b'sercap.py' in cmd:
                pb = [e for e in env if e.startswith(b'PIBOARD=')]
                if (pb[0][8:].decode() if pb else 'pi3') == self.name:
                    return True
        return False

    def caplog(self):
        logs = sorted(glob.glob(self.capdir + '/2*.log'))
        return logs[-1] if logs else None


class Console:
    """the network console: one connection per command, held ones for loops"""
    def __init__(self, addr, token):
        self.addr, self.tok = addr, token
        self.c = None; self.lk = threading.Lock(); self.sessions = 0

    def open(self, timeout=15):
        c = socket.create_connection((self.addr, 17010), timeout=timeout)
        c.settimeout(3.0); time.sleep(0.6)
        try:
            c.recv(4096)
        except socket.timeout:
            pass
        c.sendall((self.tok + '\n').encode())
        try:
            c.recv(4096)
        except socket.timeout:
            pass
        return c

    def sh(self, cmds, limit=60):
        """run commands in the one kept session (std loaded); a new session only when it drops.
        Every session is a shell on the board, and with a large live heap the native
        collector may never free one (2026-11-07), so a sampler that opened one a
        minute would grow the heap it measures."""
        with self.lk:
            for attempt in (0, 1):
                try:
                    if self.c is None:
                        self.c = self.open(); self.sessions += 1
                        self._run(self.c, ['load std'], 30)
                    return self._run(self.c, list(cmds), limit)
                except OSError:
                    try:
                        self.c.close()
                    except Exception:
                        pass
                    self.c = None
                    if attempt:
                        raise

    def _run(self, c, cmds, limit):
        out = b''
        if True:
            for cmd in cmds:
                c.sendall((cmd + '; echo @@SOAKEND@@\n').encode())
                t0 = time.time(); buf = b''
                while b'@@SOAKEND@@' not in buf.replace(b'echo @@SOAKEND@@', b'') and time.time() - t0 < limit:
                    try:
                        d = c.recv(65536)
                        if not d:
                            break
                        buf += d
                    except socket.timeout:
                        pass
                if b'@@SOAKEND@@' not in buf.replace(b'echo @@SOAKEND@@', b''):
                    raise OSError('no answer to %r in %d s' % (cmd[:40], limit))
                out += buf.replace(b'echo @@SOAKEND@@', b'').replace(b'@@SOAKEND@@', b'')
        return out.decode(errors='replace').replace('\r', '')

    def put(self, path, data):
        """write a file on the board: cat on its own session, closed for EOF"""
        c = self.open()
        c.sendall(('cat > %s\n' % rcq(path)).encode()); time.sleep(0.5)
        c.sendall(data); time.sleep(0.5)
        c.shutdown(socket.SHUT_WR); time.sleep(1.0); c.close()

    def hold(self, cmd):
        """a session that stays open while cmd runs (closing it ends its loops)"""
        c = self.open()
        c.sendall((cmd + '\n').encode())
        c.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 60)
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 15)
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 4)
        return c


class Serial:
    """the serial console: written here, read back from the capture"""
    def __init__(self, info):
        self.info = info
        import serial as _s
        self._serial = _s

    def _type(self, line):
        s = self._serial.Serial(self.info.port, 115200, timeout=0.5)
        for ch in (line + '\r').encode():
            s.write(bytes([ch])); s.flush(); time.sleep(0.01)
        s.close()

    def sh(self, cmds, limit=60):
        out = ''
        for cmd in ['load std'] + list(cmds):
            mark = 'SOAK%d' % int(time.time() * 1000 % 1e9)
            log = self.info.caplog(); off = os.path.getsize(log)
            # the marker is printed by tr, so the echo of the typed line never matches it
            self._type(cmd + '; echo x%s | tr x y' % mark)
            t0 = time.time(); buf = ''
            while time.time() - t0 < limit:
                time.sleep(0.5)
                with open(log, errors='replace') as f:
                    f.seek(off); buf = f.read()
                if 'y' + mark in buf:
                    break
            lines = [l[10:] if re.match(r'\d\d:\d\d:\d\d  ', l) else l for l in buf.splitlines()]
            out += '\n'.join(l for l in lines if mark not in l) + '\n'
        return out

    def put(self, path, data):
        text = data.decode()
        self._type('rm -f %s' % rcq(path))
        for line in text.splitlines():
            self._type('echo %s >> %s' % (rcq(line), rcq(path)))
        time.sleep(1)

    def hold(self, cmd):
        self._type(cmd + ' &')
        return None

# ---------------------------------------------------------------- host locks

class HostRes:
    """advisory locks on the Jetson's shared resources (docs/SOAK.md)"""
    def __init__(self, board, log):
        self.dir = os.path.join(SOAKHOME, 'locks'); os.makedirs(self.dir, exist_ok=True)
        self.board, self.log = board, log; self.waits = {}

    def take(self, name, limit=900):
        f = open(os.path.join(self.dir, name), 'a+')
        t0 = time.time()
        while True:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.time() - t0 > limit:
                    f.close(); return None
                time.sleep(2)
        waited = time.time() - t0
        if waited > 1:
            self.waits[name] = self.waits.get(name, 0) + waited
            f.seek(0); holder = f.read().strip()
            self.log('host contention: waited %.0f s for %s (last holder: %s)' % (waited, name, holder or '?'))
        f.seek(0); f.truncate(); f.write('%s %s\n' % (self.board, now())); f.flush()
        return f

    def give(self, f):
        if f:
            fcntl.flock(f, fcntl.LOCK_UN); f.close()

# ---------------------------------------------------------------- loads
#
# A load is a dict: name, core (bool), needs (list of resource names),
# board (sh body run in a loop under soakd), host (a function run in a
# thread), what, and an optional pass note. Resources are probed by PROBES.

def live(name):
    """a held instance's loop condition: the run file, and its token still current ($g)"""
    return "{and {ftest -e /tmp/soak/run} {~ `{cat /tmp/soak/held/%s >[2] /dev/null} $g}}" % name


def waitrun():
    """a held session that serves for the run waits for the run to begin:
    the sinks and bt-echo are held before soakd.sh makes /tmp/soak/run,
    so their loop found no run file, ended at once and (endlisten)
    stopped their listeners. The 2026-12-12 Zero soak had no network
    sinks and no RFCOMM echo from its first minute: net refused, churn
    refused, bt-data failed every round."""
    return "while {! ftest -e /tmp/soak/run} {sleep 2}; "


def endlisten():
    """the end of a held session that started listeners in the background:
    its own listen(1) processes (process group $g, the session's own,
    never init's) killed by pid. Nothing else stopped them, so the
    sinks' and bt-echo's listeners outlived the run, and the next run's
    were refused "address in use" or "channel already announced"."""
    return ("for(p in `{ps | awk '$2 == '^$g^' && $NF ~ /^Listen/ {print $1}'}) "
            "{kill $p >[2] /dev/null}")


def ownsh(name, body):
    """a shell of its own (another VM's): it takes the instance's token as it starts"""
    return "load std; g = `{cat /tmp/soak/held/%s}; %s" % (name, body)


SOAKD_HEAD = r'''load std; load expr
mkdir -p /tmp/soak
# Each loop keeps its counts as numbers (nr runs, nt passes; a background
# block has variables of its own) and overwrites its files with them. The
# files were a line appended per iteration: /tmp is memfs, on the Dis heap,
# and the Pi 5's fs load (31 iterations a second) grew the heap by 0.6 MB an
# hour of counters, a slope that would have hidden a leak (2026-11-12).
nr = 0; nt = 0
fn tick { name = $1; nt = ${expr $nt 1 +}; echo $nt > /tmp/soak/$name/ticks }
# An iteration passes only if nothing in it failed: begin counts a run and
# sets passok, bad clears it, done ticks only if it is still set. A plain
# tick after "cmd || bad" counted failed iterations as passes (the Pi 5's
# i2c: "490 passed" with every read failing, 2026-11-08). done takes its
# argument into a variable first: inside the if block $1 is empty.
fn begin { name = $1; passok = 1; nr = ${expr $nr 1 +}; echo $nr > /tmp/soak/$name/runs }
fn done { name = $1; if {~ $passok 1} {nt = ${expr $nt 1 +}; echo $nt > /tmp/soak/$name/ticks} }
# A braced block (a backquote's, an if's body) has its own arguments: $1 is
# empty inside one, and "null list in concatenation" kills the whole loop
# (it did, for every load's first failure, 2026-11-07). So the name is taken
# into a variable first.
fn bad {
	name = $1; why = $*; passok = 0
	n = `{ls /tmp/soak/$name | grep fail | wc -l}
	echo $name >> /tmp/soak/bad
	if {! ~ $n 20 21 22 23 24 25} {
		f = /tmp/soak/$name/fail-`{date -n}
		echo $why > $f
		for(o in /tmp/soak/$name/out /tmp/soak/$name/err) { ftest -e $o && { echo '== '^$o >> $f; cat $o >> $f } }
	}
}
# The script is told its held load's name; it runs while the run file
# exists and its instance is still the current one: a held load's next
# instance writes a new token to /tmp/soak/held/<name>, and every loop
# of this one stops at its next turn, in whatever VM it runs.
heldname = $1
fn run { ftest -e /tmp/soak/run }
if {! ~ $#heldname 0} {
	heldgen = `{cat /tmp/soak/held/$heldname >[2] /dev/null}
	fn run { and {ftest -e /tmp/soak/run} {~ `{cat /tmp/soak/held/$heldname >[2] /dev/null} $heldgen} }
}
# The instance this one replaces ($2, its token) first finishes: its
# loops stop at their next turn and its teardown runs (the video
# setup's camera and listener are the run's, not the instance's: an
# old teardown run after the new setup killed the new camera, and the
# video load failed at once for the rest of the run, 2026-12-04). It
# writes its token to <name>.end when it is done; five minutes at most.
heldold = $2
if {! ~ $#heldold 0} {
	w = 0
	while {and {! ~ `{cat /tmp/soak/held/$heldname.end >[2] /dev/null} $heldold} {! ~ $w 30}} {sleep 10; w = ${expr $w 1 +}}
	if {~ $w 30} {echo instance $heldold of $heldname did not finish in five minutes}
}
# A file-system cycle waits for the host's word that a network push has
# begun (its go file), so the writes meet the push's interrupts and DMA;
# with no word in fsmaxwait seconds (no push load running) it goes anyway.
# It returns at once when the run ends.
fn fswait {
	fsn = $1; fsw = 0
	while {run && ! ftest -e /tmp/soak/$fsn/go && ! ~ $fsw $fsmaxwait} {sleep 1; fsw = ${expr $fsw 1 +}}
	rm -f /tmp/soak/$fsn/go
}
# gefs with a 4 MB block cache (the default 64 MB would fill for hours and
# look like heap growth) and its automatic snapshots kept 5 a minute and 2
# an hour, so that their count is steady within two hours
fn gefsmount {
	disk/gefs -m 4 -M main:/tmp/soak/gefs/m -M adm:/tmp/soak/gefs/a -M dump:/tmp/soak/gefs/d '#S/soakgefs' >[2] /tmp/soak/gefs/err || bad gefs mount
	echo retain main 5@m 2@h > /tmp/soak/gefs/a/ctl >[2] /tmp/soak/gefs/err || bad gefs retain
}
'''

def L(name, what, board=None, host=None, needs=(), core=False, every=None, vm0=False, setup=None, teardown=None):
    # vm0: the load starts a new sh (sh -c), which cannot load Sh in another VM
    # ("Sh": module not loaded, 2026-11-08), so it stays in VM 0 with the sink
    # setup: sh lines run once before the loops (a device's mode, as soak5.sh set them)
    # teardown: sh lines run once after them (servers the setup started)
    return dict(name=name, what=what, board=board, host=host, needs=list(needs), core=core, every=every, vm0=vm0, setup=setup, teardown=teardown)

# Intensity. Reads are cheap and stay frequent; writes to flash are small,
# verified and budgeted (bytes per day at each profile in the comments).
# --profile sets every area; --stress AREA[,AREA] raises single areas to
# 'stress'. Raw block writes need --scratch DEV=PART: without it no raw
# device is ever written (the Pi 5's NVMe is a store with data on it).
PROFILES = {
    'gentle': dict(sdr_mb=16, sdr_every=600, sdw_kb=0,    sdw_every=0,    nvr_mb=64,  nvr_every=600, nvw_kb=0,     nvw_every=0,    fs_every=3600,
                   net_mb=16, net_every=1800, churn=50,  half=2,  jit_every=900, rsa_every=600, rng_kb=256,   fuzz_every=0),
    'normal': dict(sdr_mb=16, sdr_every=120, sdw_kb=1024, sdw_every=3600, nvr_mb=64,  nvr_every=120, nvw_kb=1024,  nvw_every=300,  fs_every=1800,
                   net_mb=64, net_every=600,  churn=200, half=8,  jit_every=300, rsa_every=60,  rng_kb=4096,  fuzz_every=0),
    'stress': dict(sdr_mb=64, sdr_every=30,  sdw_kb=1024, sdw_every=600,  nvr_mb=256, nvr_every=30,  nvw_kb=16384, nvw_every=60,   fs_every=600,
                   net_mb=64, net_every=60,   churn=1000, half=32, jit_every=60,  rsa_every=10,  rng_kb=16384, fuzz_every=3600),
}
# A soak is for interactions and leaks, not for wearing flash out: what it
# needs is that writes keep happening beside everything else, not volume.
# SD writes per day: normal 24 MB, stress 144 MB (the card is the boot
# device). kfs and gefs on the NVMe scratch: about 20 and 50 MB a day at
# normal. Raw NVMe writes (--scratch nvme=PART only): normal 288 MB.
AREAS = {'storage': ('sdr_mb', 'sdr_every', 'sdw_kb', 'sdw_every', 'nvr_mb', 'nvr_every', 'nvw_kb', 'nvw_every', 'fs_every'),
         'net': ('net_mb', 'net_every', 'churn', 'half'),
         'cpu': ('jit_every', 'rsa_every', 'rng_kb'),
         'fuzz': ('fuzz_every',),
         'vm': ()}

# The file-system loads' scratch: two 1 GB ranges at the start of the
# partition --scratch fs= names, made partitions with sdctl's nvmepart for
# the run (the disk's own table is not touched), kfs's then gefs's.
FSBLOCKS = 2097152      # 512-byte blocks: 1 GB
# what a clean kfs check says; any other line is a finding
KFSOK = ('^checking file system|^check free list|^lo = [0-9]+; hi = [0-9]+$'
         '|^ *[0-9]+ (files|blocks in the file system|used blocks|free blocks|maximum qid path)$|^$')
# The Bluetooth data load: the board's listener (rfcomm channel) and what
# goes each way. 512 KB takes ~50 s at bt9p's 115200 and ~5 s at 3 Mbaud.
BTDATA_CH = 3
BTDATA_KB = 512

# The RFCOMM echo round, as source: run here, or sent to --bt-host over ssh
# (python3 -), where it prints its result as one JSON line. The Jetson's
# Bluetooth (a Realtek RTL8822CE on Realtek's rtk_btusb 3.1 with its
# rtk_btcoex) drops the link within seconds of a one-way upload: 20 of 22
# rounds to a Zero 2 W, against 0 of 9 from an Intel AX200 to the same
# board with the same kernel (1 Jan 2027). As the peer it measured itself.
BTECHO = r'''
import socket, threading, time, json
def btecho(bdaddr, ch, kb):
    n = kb * 1024
    pat = bytes(((i * 7 + (i >> 8) + (i >> 16)) & 255) for i in range(n))
    s = socket.socket(socket.AF_BLUETOOTH, socket.SOCK_STREAM, socket.BTPROTO_RFCOMM)
    s.settimeout(30)
    try:
        s.connect((bdaddr, ch))
    except OSError as e:
        s.close()
        return False, 'rfcomm connect: %s' % e
    werr = []
    def writer():
        off = 0
        try:
            while off < n:
                off += s.send(pat[off:off + 990])
        except OSError as e:
            werr.append('write at %d: %s' % (off, e))
    t0 = time.time()
    w = threading.Thread(target=writer, daemon=True); w.start()
    got = bytearray(); rerr = None
    try:
        while len(got) < n and time.time() - t0 < 600:
            b = s.recv(65536)
            if not b:
                rerr = 'the board closed after %d bytes' % len(got)
                break
            got += b
    except OSError as e:
        rerr = 'read after %d bytes: %s' % (len(got), e)
    dt = time.time() - t0
    s.close(); w.join(5)
    bad = next((i for i in range(len(got)) if got[i] != pat[i]), -1)
    note = '%d/%d KB echoed in %.0f s (%.1f KB/s)' % (len(got) // 1024, kb, dt, len(got) / 1024 / max(dt, 0.001))
    if bad >= 0:
        nb = sum(1 for i in range(len(got)) if got[i] != pat[i])
        return False, '%s; wrong from byte %d (%d bytes differ)' % (note, bad, nb)
    if werr or rerr or len(got) != n:
        return False, '%s; %s' % (note, '; '.join(werr + ([rerr] if rerr else [])) or 'short')
    return True, note
'''
# hci(3)'s status counts that are a finding whenever they rise
HCIBAD = ('framing', 'parity', 'overrun', 'dropped', 'badtype', 'refused', 'resets')

TREE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')

# Kernel complaints worth a line in the summary (an alarm only for the first group).
ALARMS = r'\b(panic|PANIC|unhandled)\b|exception:|lock loop|miller is a lazy git'
COMPLAINTS = r'out of memory|won.t halt|will not halt|ether0rx|input queue full|arena too large|no free|wedged'

LOADS = [
    # core: every board
    L('fs', 'file churn: copy, ls, write/read/remove on /tmp; /dev/memory reads', core=True, board=r'''
	cat /dis/sh.dis > /tmp/soak/fs/a >[2] /tmp/soak/fs/err || bad fs copy; rm /tmp/soak/fs/a
	ls /dis > /dev/null; ls /tmp > /dev/null
	echo hello > /tmp/soak/fs/b; cat /tmp/soak/fs/b > /tmp/soak/fs/out; ~ `{cat /tmp/soak/fs/out} hello || bad fs readback; rm /tmp/soak/fs/b
	cat /dev/memory > /dev/null
	tick fs'''),
    L('rng', '/dev/random read every minute (profile sets the size); two reads never equal', core=True, board=r'''
	dd -if /dev/random -of /dev/null -bs 65536 -count $rngcount >[2] /tmp/soak/rng/err || bad rng read
	read 32 < /dev/random > /tmp/soak/rng/a; read 32 < /dev/random > /tmp/soak/rng/b
	cmp -s /tmp/soak/rng/a /tmp/soak/rng/b && bad rng duplicate
	tick rng; sleep 60''', needs=['dd']),
    L('rsa', 'auth/rsagen -b 1024 (every minute at normal)', core=True, board=r'''
	auth/rsagen -b 1024 > /tmp/soak/rsa/out >[2] /tmp/soak/rsa/err || bad rsa rsagen
	tick rsa; sleep $rsaevery''', needs=['rsagen']),
    L('jit', 'jitbench, timed (every 5 min at normal)', core=True, board=r'''
	t0 = `{date -n}; jitbench > /tmp/soak/jit/out >[2] /tmp/soak/jit/err || bad jit jitbench
	echo $t0 `{date -n} >> /tmp/soak/jit/times
	tick jit; sleep $jitevery''', needs=['jitbench']),
    L('sd', 'SD card raw reads (16 MB every 2 min at normal); never writes the raw device', core=True, board=r'''
	dd -if $sdraw -of /dev/null -bs 65536 -count $sdrcount >[2] /tmp/soak/sd/err || bad sd read
	tick sd; sleep $sdrevery''', needs=['sdraw', 'dd']),
    L('sd-write', 'a file on the card written, read back, compared and removed (1 MB an hour at normal: 24 MB a day)', core=True, board=r'''
	dd -if /dev/random -of /tmp/soak/sd-write/x -bs 1024 -count $sdwkb >[2] /dev/null
	cp /tmp/soak/sd-write/x /n/dos/soak.tmp >[2] /tmp/soak/sd-write/err; cmp /tmp/soak/sd-write/x /n/dos/soak.tmp > /tmp/soak/sd-write/out >[2=1] || bad sd-write verify
	rm -f /n/dos/soak.tmp /tmp/soak/sd-write/x
	tick sd-write; sleep $sdwevery''', needs=['dd', 'budget:sd']),
    L('tls', 'TLS 1.3 to httpd(8) in the emulator on the Jetson (CNSA 2.0 core both ends), verified against the run\'s CA, every 2 min', core=True, board=r'''
	# sh -c, not @{}: @ does not fork the name space, and the bind leaked over the
	# loops' /lib/certs (tls-live then failed against the run's CA alone, 2026-11-07)
	sh -c 'bind /tmp/soak/certs /lib/certs; tlsperf -n 1 https://'^$jetson^':'^$tlsport^'/ > /tmp/soak/tls/out >[2] /tmp/soak/tls/err'
	grep -s 'HTTP 200' /tmp/soak/tls/out || bad tls handshake-or-get
	tick tls; sleep 120''', needs=['tlsperf', 'tlsserver', 'clock', 'console'], vm0=True),
    L('net', '64 MB into the board and 64 MB out, every 10 min; rates logged', core=True,
      host='net', needs=['wired']),
    L('console', 'the serial shell still runs a command, hourly (the 2026-11-07 wedge)', core=True,
      host='console', needs=['serial']),
    # gated
    L('tls-live', 'tls_live_test against example.com and cloudflare.com every 10 min (flagged, not judged)', board=r'''
	/dis/tests/tls_live_test.dis > /tmp/soak/tls-live/out >[2] /tmp/soak/tls-live/err || bad tls-live
	tick tls-live; sleep 600''', needs=['tls_live_test', 'clock', 'internet']),
    L('nvme', 'NVMe raw reads (64 MB every 2 min at normal); never writes', board=r'''
	dd -if '#S/nvme0' -of /dev/null -bs 131072 -count $nvrcount >[2] /tmp/soak/nvme/err || bad nvme read
	tick nvme; sleep $nvrevery''', needs=['nvme', 'dd']),
    L('nvme-write', 'write, read back, compare on the declared scratch partition only (--scratch nvme=PART; 1 MB every 5 min at normal)', board=r'''
	dd -if /dev/random -of /tmp/soak/nvme-write/x -bs 8192 -count $nvwblocks >[2] /dev/null
	dd -if /tmp/soak/nvme-write/x -of $nvscratch -bs 8192 >[2] /tmp/soak/nvme-write/err
	dd -if $nvscratch -of /tmp/soak/nvme-write/y -bs 8192 -count $nvwblocks >>[2] /tmp/soak/nvme-write/err
	cmp /tmp/soak/nvme-write/x /tmp/soak/nvme-write/y > /tmp/soak/nvme-write/out >[2=1] || bad nvme-write verify
	rm -f /tmp/soak/nvme-write/x /tmp/soak/nvme-write/y
	tick nvme-write; sleep $nvwevery''', needs=['nvme', 'dd', 'scratch:nvme', 'budget:nvme']),
    L('kfs', 'kfs(4) on 1 GB of the NVMe scratch (--scratch fs=PART): 40 files of 8 KB written, read back and removed every 30 min at normal, begun inside a network push; checked hourly; restarted every 6 h and a file kept since the start compared', board=r'''
	fswait kfs
	if {run} {
		k = /tmp/soak/kfs
		ftest -e $k/m/keep/k || bad kfs not-mounted
		mkdir -p $k/m/c
		ok = 1; for(i in $fsfiles) {cp $k/src $k/m/c/f$i >[2] $k/err || ok = 0}; ~ $ok 1 || bad kfs write
		ok = 1; for(i in $fsfiles) {cmp -s $k/src $k/m/c/f$i || ok = 0}; ~ $ok 1 || bad kfs readback
		rm -r $k/m/c >[2] $k/err || bad kfs remove
		kn = ${expr $kn 1 +}
		if {~ ${expr $kn 2 %} 0} {
			disk/kfscmd -n soakkfs check > $k/out >[2=1] || bad kfs check
			grep -v $kfsok $k/out > $k/err; grep -s . $k/err && bad kfs check-found
		}
		if {~ ${expr $kn 12 %} 0} {
			unmount $k/m; sleep 5
			ftest -e /chan/kfs.soakkfs.cmd && bad kfs server-stayed
			mount -c {disk/kfs -n soakkfs '#S/soakkfs'} $k/m >[2] $k/err || bad kfs remount
			cmp -s $k/keep $k/m/keep/k || bad kfs kept-file-changed
		}
	}
	tick kfs''', needs=['scratch:fs', 'kfstools'], setup=r'''{
	echo nvmepart soakkfs $kfsstart $fsblocks > '#S/sdctl'
	mkdir -p /tmp/soak/kfs/m
	mount -c {disk/kfs -r -n soakkfs '#S/soakkfs'} /tmp/soak/kfs/m
	read 8192 < /dev/random > /tmp/soak/kfs/src
	dd -if /dev/random -of /tmp/soak/kfs/keep -bs 1024 -count 256 >[2] /dev/null
	mkdir /tmp/soak/kfs/m/keep; cp /tmp/soak/kfs/keep /tmp/soak/kfs/m/keep/k
}''', teardown='unmount /tmp/soak/kfs/m'),
    L('gefs', 'gefs(4) on 1 GB of the NVMe scratch: the same files, synced, read back; a snapshot kept while its file changes, then deleted; every 30 min at normal, begun inside a network push; checked hourly; halted, checked offline and restarted every 6 h, a file kept since the start compared', board=r'''
	fswait gefs
	if {run} {
		g = /tmp/soak/gefs
		ftest -e $g/m/keep || bad gefs not-mounted
		mkdir -p $g/m/c
		ok = 1; for(i in $fsfiles) {cp $g/src $g/m/c/f$i >[2] $g/err || ok = 0}; ~ $ok 1 || bad gefs write
		echo sync > $g/a/ctl >[2] $g/err || bad gefs sync
		ok = 1; for(i in $fsfiles) {cmp -s $g/src $g/m/c/f$i || ok = 0}; ~ $ok 1 || bad gefs readback
		echo before > $g/m/snapf
		echo snap main soak > $g/a/ctl >[2] $g/err || bad gefs snap
		echo after > $g/m/snapf
		~ `{cat $g/d/soak/snapf} before || bad gefs snapshot-changed
		~ `{cat $g/m/snapf} after || bad gefs main-write
		echo delsnap soak > $g/a/ctl >[2] $g/err || bad gefs delsnap
		rm -r $g/m/c $g/m/snapf >[2] $g/err || bad gefs remove
		gn = ${expr $gn 1 +}
		if {~ ${expr $gn 2 %} 0} {echo check > $g/a/ctl >[2] $g/err || bad gefs check}
		if {~ ${expr $gn 12 %} 0} {
			echo halt > $g/a/ctl; unmount $g/m; unmount $g/a; unmount $g/d; sleep 5
			disk/gefs -c '#S/soakgefs' > $g/out >[2=1]
			grep -s 'not ok' $g/out && bad gefs offline-check
			gefsmount
			cmp -s $g/keep $g/m/keep || bad gefs kept-file-changed
		}
	}
	tick gefs''', needs=['scratch:fs', 'gefstools'], setup=r'''{
	echo nvmepart soakgefs $gefsstart $fsblocks > '#S/sdctl'
	mkdir -p /tmp/soak/gefs/m /tmp/soak/gefs/a /tmp/soak/gefs/d
	disk/gefs -r `{cat /dev/user} '#S/soakgefs'
	gefsmount
	read 8192 < /dev/random > /tmp/soak/gefs/src
	dd -if /dev/random -of /tmp/soak/gefs/keep -bs 1024 -count 256 >[2] /dev/null
	cp /tmp/soak/gefs/keep /tmp/soak/gefs/m/keep
	# the block cache filled now, before the heap's baseline is taken
	dd -if /dev/random -of /tmp/soak/gefs/m/warm -bs 65536 -count 96 >[2] /dev/null
	cat /tmp/soak/gefs/m/warm > /dev/null; rm /tmp/soak/gefs/m/warm
	echo sync > /tmp/soak/gefs/a/ctl
}''', teardown='''echo halt > /tmp/soak/gefs/a/ctl >[2] /dev/null
unmount /tmp/soak/gefs/m; unmount /tmp/soak/gefs/a; unmount /tmp/soak/gefs/d'''),
    L('spi', 'SPI loopback compare', board=r'''
	read 8192 < /dis/sh.dis > /tmp/soak/spi/s; cat /tmp/soak/spi/s > '#Q/spi0'; cat '#Q/spi0' > /tmp/soak/spi/r
	cmp /tmp/soak/spi/s /tmp/soak/spi/r > /tmp/soak/spi/out >[2=1] || bad spi compare
	tick spi; sleep 1''', needs=['spi'], setup="echo loop 1 > '#Q/spictl'"),
    L('i2c', 'I2C reads', board=r'''
	read 1 < '#J/i2c1data' > /dev/null >[2] /tmp/soak/i2c/err || bad i2c read
	tick i2c; sleep 1''', needs=['i2c', 'i2cdev'], setup="echo addr $i2caddr > '#J/i2c1ctl'"),
    L('gpio', 'the loopback jig: drive each pair both ways', board=r'''
	for(p in $gpiopairs) {
		x = `{echo $p | sed 's/:.*//'}; y = `{echo $p | sed 's/.*://'}
		echo 1 > '#G/gpio/'^$x^'/level'; ~ `{cat '#G/gpio/'^$y^'/level'} 1 || bad gpio $x $y high
		echo 0 > '#G/gpio/'^$x^'/level'; ~ `{cat '#G/gpio/'^$y^'/level'} 0 || bad gpio $x $y low
	}
	tick gpio; sleep 1''', needs=['gpiojig']),
    L('bt-scan', 'Bluetooth inquiry and LE scan on the board, held off while the Jetson\'s bt and bt-data rounds run', board=r'''
	# not beside the Jetson's rounds (btquiet): an inquiry takes the radio
	# from a link, and on a Zero 2 W the link was dropped
	while {ftest -e /tmp/soak/btquiet} {sleep 2}
	cat /net/bt/scan > /dev/null >[2] /tmp/soak/bt-scan/err || bad bt-scan inquiry
	sleep 20
	while {ftest -e /tmp/soak/btquiet} {sleep 2}
	ftest -e /net/bt/lescan && { cat /net/bt/lescan > /dev/null >[2] /tmp/soak/bt-scan/err || bad bt-scan lescan }
	tick bt-scan; sleep 20''', needs=['bt']),
    L('bt', 'from the Bluetooth peer (--bt-host, else the Jetson): l2ping x20 every 10 min (its radio reserved)', host='bt', needs=['bt', 'bdaddr', 'btpeer']),
    L('bt-data', 'from the Bluetooth peer (--bt-host, else the Jetson): an RFCOMM echo of %d KB through the board\'s bt9p, every byte checked, every 10 min (its radio reserved)' % (BTDATA_KB,),
      host='bt-data', needs=['bt', 'bdaddr', 'btpeer']),
    L('hci', 'the radio\'s line through #H (hci(3)): its status every 2 min; a framing, parity, overrun, dropped, bad-type or refused count risen, '
      'lost framing, a reset or the device closed fails, as does no traffic while bt-scan runs', host='hci', needs=['bt', 'hci']),
    L('wifi', '32 MB pushed to the Wi-Fi address every 10 min', host='wifi', needs=['wifi']),
    L('usbnet', '32 MB each way over the USB gadget link every 10 min (gadget reserved)', host='usbnet', needs=['usbnet']),
    L('video', 'camsrv(4)\'s simulated sensor (288x162, 30 fps; Bayer to I420) held for the run with videnc(1) beside it and exported on 8704; read whole as a live viewer reads it, a minute at a time', board=r'''
	# into new and then over out, so that the sampler always finds a whole reading
	/dis/tests/feedrate.dis /tmp/soak/video/v/0 60 > /tmp/soak/video/new >[2] /tmp/soak/video/err || bad video feedrate
	cp /tmp/soak/video/new /tmp/soak/video/out
	grep -s 'frames=[0-9][0-9][0-9]' /tmp/soak/video/out || bad video few-frames
	tick video''', needs=['videotools'], setup=r'''{
	mkdir -p /tmp/soak/video/v
	mount {camsrv -t} /tmp/soak/video/v
	mount -a {videnc /tmp/soak/video/v/0} /tmp/soak/video/v/0
	# the listener in a process group of its own, so that the teardown stops it
	# and the exports it started (they hold the name space, and camsrv with it)
	# (its shell stays, so that the group has a member the teardown can name)
	{pctl newpgrp; echo ${pid} > /tmp/soak/video/lpid; listen -A 'tcp!*!8704' {export /tmp/soak/video/v}; while {ftest -e /tmp/soak/video/lpid} {sleep 30}} &
}''', teardown='''p = `{cat /tmp/soak/video/lpid}; rm -f /tmp/soak/video/lpid; echo killgrp > /prog/$p/ctl >[2] /dev/null
kill -g Camsrv Videnc > /dev/null >[2] /dev/null
unmount /tmp/soak/video/v >[2] /dev/null'''),
    L('video-remote', 'the board\'s feed as JPEG on the Jetson (vidjpeg(1) in its emulator, over Ethernet), read as a live viewer 5 min every 30 min', host='video-remote', needs=['videotools', 'hostemu', 'wired']),
    L('draw', 'drawbench every 30 s', board=r'''
	sh -c 'bind -a ''#i'' /dev; drawbench > /tmp/soak/draw/out >[2] /tmp/soak/draw/err' || bad draw drawbench
	tick draw; sleep 30''', needs=['drawbench', 'display'], vm0=True),
    L('board', 'RTC, fan, NVMe status reads', board=r'''
	for(f in '#r/rtc' '#P/fanrpm' '#S/nvmestat') { ftest -e $f && { cat $f > /dev/null >[2] /tmp/soak/board/err || bad board $f } }
	tick board; sleep 10''', needs=['boarddevs']),
    L('vm', 'jitbench held in VMs 1 and 2', host='vm', needs=['vm', 'jitbench']),
    L('vmstress', 'vmstress(1) across VMs (--vmstress)', host='vmstress', needs=['vm', 'vmstress', 'opt:vmstress']),
    L('churn', 'TCP connection churn: connects and closes, and half-open connections held 60 s (200 and 8 every 10 min at normal); the board conversations must come back', core=True,
      host='churn', needs=['wired']),
    L('latency', 'ping the wired address every minute: average and maximum round trip', core=True, host='latency', needs=['wired']),
    L('fuzz', 'sysfuzz for 10 min an hour, scratch in /tmp (no flash writes) (--stress fuzz)', board=r'''
	/dis/tests/sysfuzz.dis -s `{date -n} -t 600 -e 5 -p 6 -d /tmp/soak/fuzz/scratch > /tmp/soak/fuzz/out >[2] /tmp/soak/fuzz/err
	grep -s 'sysfuzz: done' /tmp/soak/fuzz/out || bad fuzz not-done
	rm -rf /tmp/soak/fuzz/scratch; mkdir -p /tmp/soak/fuzz/scratch
	tick fuzz; sleep $fuzzevery''', needs=['sysfuzz', 'opt:fuzz']),
    L('flood', 'console flood: 80-column lines to #c/cons as fast as the UART takes them (--flood)', host='flood',
      needs=['console', 'opt:flood']),
]

# ---------------------------------------------------------------- the run

class Run:
    def __init__(self, a):
        self.a = a
        self.info = BoardInfo(a.board)
        self.tok = open(os.path.join(PITOOLS, 'netcons.token')).read().strip()
        self.jetson = jetson_addr()
        self.t0 = time.time()
        self.stop = threading.Event()
        self.res = {}           # resource -> (bool, why)
        self.state = {}         # load -> 'run' | 'skip: why' | 'lost at ...: why'
        self.hostfail = {}      # load -> count
        self.hostpass = {}
        self.rates = {}
        self.kernel = None
        self.gpiopairs = None
        # One TLS server for every run, on 8444, which the Jetson's firewall
        # opens to the LAN for it (2026-12-11). It was 8443, the only port open
        # then; but 8443 is the TAK web API's (nerva3), and from 2026-12-04 a
        # hosted emulator held it, so every run skipped the tls load.
        self.tlsport = 8445	# 8444 was openssl s_server's (see tlsserver); the firewall opens both to the LAN
        self.lat = []
        self.churnres = []
        # intensity: the profile, raised to 'stress' in the areas named
        self.iv = dict(PROFILES[a.profile])
        for area in a.stress:
            if area not in AREAS:
                sys.exit('soak: no stress area %r (have %s)' % (area, ', '.join(AREAS)))
            for k in AREAS[area]:
                self.iv[k] = PROFILES['stress'][k]
        self.scratch = dict(x.split('=', 1) for x in a.scratch)
        self.fsgo = []; self.fsdriver = None; self.fsnext = 0
        self.vfps = {}; self.vlast = None

    # transport ----------------------------------------------------------
    def connect(self):
        self.cons = None; self.ser = None
        if self.info.port and os.path.exists(self.info.port) and self.info.capturing():
            self.ser = Serial(self.info)
        if self.info.addr and not self.a.serial_only:
            try:
                Console(self.info.addr, self.tok).sh(['echo ok'], 15)
                self.cons = Console(self.info.addr, self.tok)
            except OSError:
                pass
        self.drv = self.cons or self.ser
        if self.drv is None:
            sys.exit('soak: %s has neither a network console nor a captured serial line' % self.info.name)

    def sh(self, *cmds, limit=60):
        return self.drv.sh(cmds, limit)

    # probes -------------------------------------------------------------
    def probe(self):
        r = {}
        r['console'] = (self.cons is not None, 'network console' if self.cons else 'no network console (serial only)')
        r['serial'] = (self.ser is not None, 'captured serial line' if self.ser else
                       ('no serial cable in ~/pitools/boards' if not self.info.port else 'serial not captured (start sercap.py)'))
        out = self.sh(
            "for(f in jitbench drawbench memtouch auth/rsagen vm zeros tlsperf vmstress tests/tls_live_test tests/sysfuzz dd cmp camsrv videnc tests/feedrate disk/kfs disk/kfscmd disk/gefs) { ftest -e /dis/$f.dis && echo HAVE $f }",
            "cat '#S/sdctl' >[2] /dev/null | grep '^part '",
            "for(f in '#S/sdcard' '#S/sd0' '#S/nvme0' '#Q/spi0' '#J/i2c1data' '#r/rtc' '#P/fanrpm' '#P/cputemp' '#S/nvmestat' /dev/memtags /dev/heapaudit /net/bt/status '#H/hci0/status' '#i/draw') { ftest -e $f && echo DEV $f }",
            "ls '#X' >[2] /dev/null > /dev/null && echo DEV vm",
            "cat /net/bt/status >[2] /dev/null | grep '^(up|transport) '",
            "cat /net/ipifc/*/status | grep '^device|^	[0-9]'",
            "echo BOARDTIME `{date -n}",
            limit=60)
        have = set(re.findall(r'HAVE (\S+)', out)); dev = set(re.findall(r'DEV (\S+)', out))
        def tool(n):
            return (n in have, '/dis/%s.dis' % n + ('' if n in have else ' missing'))
        for n in ('jitbench', 'drawbench', 'memtouch', 'vmstress', 'tlsperf', 'dd'):
            r[n] = tool(n)
        r['rsagen'] = tool('auth/rsagen')
        r['tls_live_test'] = tool('tests/tls_live_test')
        r['sysfuzz'] = tool('tests/sysfuzz')
        r['budget:sd'] = (self.iv['sdw_kb'] > 0, 'profile %s writes no files to the card' % self.a.profile)
        r['budget:nvme'] = (self.iv['nvw_kb'] > 0, 'profile %s writes nothing to NVMe' % self.a.profile)
        r['scratch:nvme'] = ('nvme' in self.scratch, 'no --scratch nvme=PART (NVMe is never written without one)')
        r['scratch:fs'] = self.fsscratch(out)
        r['kfstools'] = ('disk/kfs' in have and 'disk/kfscmd' in have, '/dis/disk/kfs.dis and kfscmd.dis')
        r['gefstools'] = ('disk/gefs' in have, '/dis/disk/gefs.dis')
        r['videotools'] = (all(t in have for t in ('camsrv', 'videnc', 'tests/feedrate')), '/dis/camsrv.dis, videnc.dis, tests/feedrate.dis')
        emu = os.path.join(TREE, 'emu', 'Linux', 'o.emu')
        r['hostemu'] = (os.path.exists(emu) and all(os.path.exists(os.path.join(TREE, 'dis', f)) for f in ('vidjpeg.dis', 'tests/feedrate.dis')),
                        'the Jetson\'s emulator and dis/vidjpeg.dis, dis/tests/feedrate.dis in %s' % os.path.normpath(TREE))
        sd = [d for d in ("'#S/sdcard'", "'#S/sd0'") if d.strip("'") in dev]
        r['sdraw'] = (bool(sd), sd[0].strip("'") if sd else 'no raw SD device (#S/sdcard, #S/sd0)')
        self.sdraw = sd[0] if sd else None
        for k, d in (('nvme', '#S/nvme0'), ('spi', '#Q/spi0'), ('i2c', '#J/i2c1data')):
            r[k] = (d in dev, d + ('' if d in dev else ' missing'))
        r['boarddevs'] = (any(d in dev for d in ('#r/rtc', '#P/fanrpm', '#S/nvmestat')), 'RTC/fan/nvmestat')
        # an I2C load needs a device that answers; a bus with nothing on it is absent hardware
        if r['i2c'][0]:
            o = self.sh("echo addr %s > '#J/i2c1ctl' >[2] /dev/null; read 1 < '#J/i2c1data' > /dev/null >[2=1] && echo I2CACK" % self.a.i2c_addr, limit=20)
            r['i2cdev'] = ('I2CACK' in o, ('a device at %s on i2c1' % self.a.i2c_addr) if 'I2CACK' in o else
                           ('no device acknowledges at %s on i2c1; a real test needs one fitted, e.g. a 24Cxx EEPROM at 0x50 '
                            '(or --i2c-addr for another device)' % self.a.i2c_addr))
        else:
            r['i2cdev'] = (False, 'no i2c1')
        r['memtags'] = ('/dev/memtags' in dev, '/dev/memtags')
        r['heapaudit'] = ('/dev/heapaudit' in dev, '/dev/heapaudit')
        r['cputemp'] = ('#P/cputemp' in dev, '#P/cputemp')
        r['display'] = ('#i/draw' in dev, '#i/draw (a display)')
        r['vm'] = ('vm' in dev and 'vm' in have, '#X and /dis/vm.dis')
        r['bt'] = ('up 1' in out, '/net/bt up' if 'up 1' in out else '/net/bt not up (no /n/dos/bt?)')
        r['bdaddr'] = (self.info.bdaddr is not None, 'Bluetooth address in ~/pitools/boards')
        r['btpeer'] = self.btpeer()
        # the radio's line through #H, with bt9p on it rather than on #t's eia
        onh = re.search(r'^transport \S*hci0/data', out, re.M) is not None
        r['hci'] = ('#H/hci0/status' in dev and onh,
                    '#H, bt9p on /dev/hci0/data' if '#H/hci0/status' in dev and onh else
                    ('#H, but bt9p is not on /dev/hci0/data' if '#H/hci0/status' in dev else 'no #H (hci(3)) in this kernel'))
        addrs = re.findall(r'^\t(\d+\.\d+\.\d+\.\d+) ', out, re.M)
        devs = re.findall(r'^device (\S+)', out, re.M)
        ifs = list(zip(devs, addrs))
        self.wired = self.info.addr
        self.usbaddr = next((a for d, a in ifs if a.startswith('192.168.57.')), None)
        self.wifiaddr = next((a for d, a in ifs if a != self.info.addr and not a.startswith(('192.168.57.', '127.'))
                              and 'loopback' not in d and d != '/net/ether0'), None)
        r['wired'] = (self.info.addr in addrs if self.info.addr else False, 'wired address %s' % self.info.addr)
        r['usbnet'] = (self.usbaddr is not None, 'gadget link %s' % (self.usbaddr or 'down'))
        # the wifi load pushes to a Wi-Fi address beside the one the run drives
        # the board by; a board whose only address is its Wi-Fi's (the Zero
        # 2 W) has its Wi-Fi tested by the net load instead
        r['wifi'] = (self.wifiaddr is not None, 'Wi-Fi %s' % (self.wifiaddr or
                     'is the address the run drives the board by: net tests it' if self.info.addr and
                     any(d not in ('/net/ether0',) and 'loopback' not in d and a == self.info.addr for d, a in ifs)
                     else 'no Wi-Fi address beside the wired one'))
        m = re.search(r'BOARDTIME (\d+)', out)
        bt = int(m.group(1)) if m else 0
        r['clock'] = (abs(bt - time.time()) < 300, 'board clock %s' % (time.strftime('%Y-%m-%d %H:%M', time.gmtime(bt)) if m else '?'))
        r['internet'] = (subprocess.run(['ping', '-c1', '-W2', '1.1.1.1'], capture_output=True).returncode == 0, 'Jetson reaches 1.1.1.1')
        r['tlsserver'] = (getattr(self, 'tlsup', False) and ':%d ' % self.tlsport in subprocess.run(['ss', '-ltn'], capture_output=True, text=True).stdout,
                          'httpd(8) over TLS in the emulator on %s:%d' % (self.jetson, self.tlsport))
        r['gpiojig'] = (getattr(self, 'gpiopairs', None) is not None, 'loopback jig fitted' if getattr(self, 'gpiopairs', None) else 'no loopback jig')
        r['opt:vmstress'] = (self.a.vmstress or 'vm' in self.a.stress, '--vmstress or --stress vm')
        r['opt:fuzz'] = (self.iv['fuzz_every'] > 0, '--stress fuzz or --profile stress')
        r['opt:flood'] = (self.a.flood, '--flood')
        return r

    def fsscratch(self, out):
        """the file-system loads' two ranges, from the partition --scratch fs= names
        (an NVMe one only: the card is the boot device)"""
        want = self.scratch.get('fs')
        self.fsrange = None
        if not want:
            return (False, 'no --scratch fs=PART (an NVMe partition the kfs and gefs loads may use 2 GB of)')
        name = want.replace('#S/', '').strip("'")
        parts = {m.group(1): (int(m.group(2)), int(m.group(3))) for m in re.finditer(r'^part (\S+) (\d+) (\d+)$', out, re.M)}
        if not name.startswith('nvme'):
            return (False, '--scratch fs=%s: only an NVMe partition' % want)
        if name not in parts:
            return (False, '--scratch fs=%s: no such partition in #S/sdctl' % want)
        off, n = parts[name]
        if n < 2 * FSBLOCKS:
            return (False, '--scratch fs=%s: %d MB, 2048 needed' % (want, n // 2048))
        self.fsrange = (off, off + FSBLOCKS)
        return (True, '%s: kfs at block %d, gefs at %d, 1 GB each' % (name, off, off + FSBLOCKS))

    def choosevm(self):
        """VM 1 for the loops if it exists and sees /tmp/soak, /n/dos and /net as VM 0 does"""
        if self.a.loops_vm is not None:
            return self.a.loops_vm
        if not self.res.get('vm', (False,))[0]:
            return 0
        out = self.sh("vm 1 sh -c 'load std; for(f in /tmp/soak /n/dos /net/tcp) { ftest -e $f && echo VMSEES $f >> /tmp/soak/vmprobe }'",
                      'sleep 3', 'cat /tmp/soak/vmprobe >[2] /dev/null', 'rm -f /tmp/soak/vmprobe', limit=40)
        seen = set(re.findall(r'VMSEES (\S+)', out))
        if seen >= {'/tmp/soak', '/n/dos', '/net/tcp'}:
            return 1
        self.log('VM 1 does not see %s; loops stay in VM 0' % ', '.join(sorted({'/tmp/soak', '/n/dos', '/net/tcp'} - seen)))
        return 0

    def options(self):
        a = self.a
        return 'hours=%g profile=%s stress=%s vmstress=%s flood=%s batteries=%s scratch=%s loopsvm=%s' % (
            a.hours, a.profile, ','.join(a.stress) or '-', a.vmstress, a.flood, a.batteries,
            ','.join(a.scratch) or '-', getattr(self, 'loopsvm', 'auto' if a.loops_vm is None else a.loops_vm))

    def gate(self, load, r):
        miss = [n for n in load['needs'] if not r.get(n, (False, n + ' unknown'))[0]]
        return miss

    # board preparation ---------------------------------------------------
    def setclock(self):
        self.sh('echo %d > /dev/time' % int(time.time() * 1e6))

    def probejig(self):
        pairs = [(4, 17), (27, 22), (5, 6), (13, 19)]
        cmds = []
        for x, y in pairs:
            cmds.append("echo function out > '#G/gpio/%d/ctl' >[2] /dev/null; echo function in > '#G/gpio/%d/ctl' >[2] /dev/null; "
                        "echo 1 > '#G/gpio/%d/level' >[2] /dev/null; echo P%d:%d `{cat '#G/gpio/%d/level' >[2] /dev/null}; "
                        "echo 0 > '#G/gpio/%d/level' >[2] /dev/null; echo Q%d:%d `{cat '#G/gpio/%d/level' >[2] /dev/null}" % (x, y, x, x, y, y, x, x, y, y))
        out = self.sh(*cmds)
        fitted = [(x, y) for x, y in pairs if re.search(r'P%d:%d 1\b' % (x, y), out) and re.search(r'Q%d:%d 0\b' % (x, y), out)]
        self.gpiopairs = fitted or None

    def tlsserver(self):
        """the shared test server: InferNode's own httpd(8) over TLS 1.3, in the
        hosted emulator on the Jetson, with one CA and one server certificate in
        ~/soak/tls-cnsa (made once, valid 10 years), both P-384 signed with
        SHA-384. The server is started if nothing listens on the port, detached
        so that it outlives this run and serves the others.

        It was openssl s_server (~/soak/tls, port 8444, a P-256 certificate
        under an RSA-2048 CA). Since the tree's TLS speaks CNSA 2.0's core alone
        (legacy(2): SecP384r1MLKEM1024, AES-256-GCM-SHA384, P-384 and RSA-3072
        signatures), and the Jetson's OpenSSL 3.0.2 has no ML-KEM, every
        handshake failed: 544 in the Zero's soak of 2026-12-29, none of them the
        board's. The tree's own server speaks what the board speaks and tests
        both ends."""
        d = os.path.join(SOAKHOME, 'tls-cnsa'); os.makedirs(os.path.join(d, 'www'), exist_ok=True)
        os.makedirs(os.path.join(d, 'certs'), exist_ok=True)
        root = os.path.normpath(TREE)
        emu = os.path.join(root, 'emu', 'Linux', 'o.emu')
        if not os.access(emu, os.X_OK):
            self.log('TLS server: no emulator at %s; tls not run' % emu)
            self.tlsup = False
            return
        def o(*args):
            subprocess.run(['openssl'] + list(args), cwd=d, capture_output=True, check=True)
        def srvcert():
            open(os.path.join(d, 'san.ext'), 'w').write(
                'subjectAltName=IP:%s\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth\n' % self.jetson)
            o('req', '-new', '-key', 'srv.key', '-subj', '/CN=%s' % self.jetson, '-out', 'srv.csr')
            o('x509', '-req', '-sha384', '-in', 'srv.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial',
              '-days', '3650', '-extfile', 'san.ext', '-out', 'srv.pem')
        if not os.path.exists(os.path.join(d, 'certs', 'ca.der')):
            o('req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:secp384r1', '-sha384', '-nodes',
              '-keyout', 'ca.key', '-out', 'ca.pem', '-days', '3650', '-subj', '/CN=SoakCNSACA',
              '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=critical,keyCertSign,cRLSign')
            o('ecparam', '-name', 'secp384r1', '-genkey', '-noout', '-out', 'srv.key')
            srvcert()
            o('x509', '-in', 'ca.pem', '-outform', 'der', '-out', os.path.join('certs', 'ca.der'))
        open(os.path.join(d, 'www', 'index.html'), 'w').write('soak TLS (CNSA 2.0 core)\n')
        #
        # The server's certificate names the Jetson's address, and that
        # moves with its DHCP lease: made at .151, it was still .151 after
        # the Jetson became .116 (2026-12-04), and the board's client
        # refuses it by name. So a certificate naming another address is
        # made again under the same CA, and a server of ours still serving
        # the old one is stopped, by pid, to be started again below.
        #
        san = subprocess.run(['openssl', 'x509', '-in', os.path.join(d, 'srv.pem'), '-noout', '-ext', 'subjectAltName'],
                             capture_output=True, text=True).stdout
        if 'IP Address:%s' % self.jetson not in san:
            srvcert()
            for l in subprocess.run(['ss', '-ltnpH'], capture_output=True, text=True).stdout.splitlines():
                m = re.search(r'\("o\.emu",pid=(\d+)', l)
                if ':%d ' % self.tlsport in l and m:
                    os.kill(int(m.group(1)), signal.SIGTERM)
                    time.sleep(1)
            self.log('TLS certificate made again for %s (it named another address)' % self.jetson)
        u = lambda f: "'#U*%s'" % os.path.join(d, f)
        listening = ':%d ' % self.tlsport in subprocess.run(['ss', '-ltn'], capture_output=True, text=True).stdout
        if not listening:
            # httpd(8) returns once it listens; the sleep keeps the emulator up
            cmd = "svc/httpd/httpd -c %s -k %s -a 'tcp!*!%d' -l %s %s; sleep 2000000000" % (
                u('srv.pem'), u('srv.key'), self.tlsport, u('httpd.log'), u('www'))
            subprocess.Popen(['setsid', emu, '-c1', '-r' + root, '/dis/sh.dis', '-c', cmd],
                             cwd=d, stdout=open(os.path.join(d, 'emu.log'), 'a'), stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
            for _ in range(20):
                time.sleep(1)
                if ':%d ' % self.tlsport in subprocess.run(['ss', '-ltn'], capture_output=True, text=True).stdout:
                    break
            self.log('TLS server started on %s:%d: httpd(8) in the emulator (shared; it stays up for other runs)' % (self.jetson, self.tlsport))
        else:
            self.log('TLS server already up on :%d (shared)' % self.tlsport)
        #
        # Whatever is listening must be the run's server: on 2026-11-21 a
        # hosted emulator's export held 8443, reset every handshake, and
        # the load counted 87 failures that were the port's, not the
        # board's. A handshake from here, by the tree's own client in the
        # emulator and verified against the run's CA (the board's check,
        # as the board makes it), says whether it is.
        #
        try:
            chk = subprocess.run([emu, '-c1', '-r' + root, '/dis/sh.dis', '-c',
                                  "bind %s /lib/certs; tlsperf -n 1 https://%s:%d/" % (u('certs'), self.jetson, self.tlsport)],
                                 stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60).stdout
        except subprocess.TimeoutExpired:
            chk = 'timed out'
        if 'HTTP 200' not in chk:
            who = subprocess.run(['ss', '-ltnp'], capture_output=True, text=True).stdout
            who = [l for l in who.splitlines() if ':%d ' % self.tlsport in l]
            self.log('TLS port %d is held by something that is not the run\'s server (%s; %s); tls not run'
                     % (self.tlsport, (who[0].split('users:')[-1] if who else 'unknown').strip(), chk.strip().splitlines()[-1:] ))
            self.tlsup = False
            return
        self.tlsup = True
        if self.cons:
            self.cons.sh(['mkdir -p /tmp/soak/certs'])
            self.cons.put('/tmp/soak/certs/ca.der', open(os.path.join(d, 'certs', 'ca.der'), 'rb').read())

    def soakd(self, loads):
        # loads that must stay in VM 0 get a script of their own when the rest go elsewhere
        here = [l for l in loads if l.get('vm0')] if self.loopsvm else []
        rest = [l for l in loads if l not in here]
        body = self.soakd_text(rest)
        self.drv.put('/tmp/soak/soakd.sh', body.encode())
        self.vm0loads = bool(here)
        if here:
            self.drv.put('/tmp/soak/soakd0.sh', self.soakd_text(here).encode())
        return body

    def soakd_text(self, loads):
        body = SOAKD_HEAD
        body += 'sdraw = %s\njetson = %s\ntlsport = %d\ni2caddr = %s\n' % (self.sdraw or "''", self.jetson, self.tlsport, self.a.i2c_addr)
        iv = self.iv
        body += ('sdrcount = %d\nsdrevery = %d\nsdwkb = %d\nsdwevery = %d\nnvrcount = %d\nnvrevery = %d\n'
                 'nvwblocks = %d\nnvwevery = %d\nnvscratch = %s\njitevery = %d\nrsaevery = %d\nrngcount = %d\nfuzzevery = %d\n') % (
            iv['sdr_mb'] * 16, iv['sdr_every'], iv['sdw_kb'], max(iv['sdw_every'], 1), iv['nvr_mb'] * 8, iv['nvr_every'],
            iv['nvw_kb'] // 8, max(iv['nvw_every'], 1), rcq(self.scratch.get('nvme', '/dev/null')), iv['jit_every'],
            iv['rsa_every'], max(iv['rng_kb'] // 64, 1), max(iv['fuzz_every'] - 600, 60))
        body += 'gpiopairs = (%s)\n' % ' '.join('%d:%d' % p for p in (self.gpiopairs or []))
        fr = getattr(self, 'fsrange', None) or (0, 0)
        body += 'kfsstart = %d\ngefsstart = %d\nfsblocks = %d\nfsmaxwait = %d\nkn = 0\ngn = 0\n' % (
            fr[0], fr[1], FSBLOCKS, iv['fs_every'] + 900)
        body += 'fsfiles = (%s)\n' % ' '.join(str(i) for i in range(1, 41))
        body += "kfsok = '%s'\n" % KFSOK
        for l in loads:
            body += 'mkdir -p /tmp/soak/%s\n' % l['name']
            if l.get('setup'):
                body += l['setup'] + ' >[2] /tmp/soak/%s/setup.err\n' % l['name']
        body += 'mkdir -p /tmp/soak/fuzz/scratch\n'
        body += 'echo > /tmp/soak/run\n'
        for l in loads:
            b = l['board'].replace('tick %s;' % l['name'], 'done %s;' % l['name'])
            b = re.sub(r'tick %s\s*$' % re.escape(l['name']), 'done %s' % l['name'], b)
            assert 'done %s' % l['name'] in b and 'tick ' not in b, 'load %s: no single tick to make a done' % l['name']
            body += '{ while {run} {\n\tbegin %s%s\n} } &\n' % (l['name'], b)
        # the host loads' listeners, held by this session too
        body += 'echo soakd-up\n'
        body += 'while {run} {sleep 30}\n'
        # servers the setups started, stopped once the loops are done (a video
        # read lasts a minute; the runner's last sample is 40 s after the end,
        # so nothing this stops is counted as a failure)
        downs = [l['teardown'] for l in loads if l.get('teardown')]
        if downs:
            body += 'sleep 70\n' + '\n'.join(downs) + '\n'
        # the next instance, if one replaced this, may now set up
        body += 'if {! ~ $#heldname 0} {echo $heldgen > /tmp/soak/held/$heldname.end}\n'
        return body

    # host loads ----------------------------------------------------------
    def every(self, secs, fn, name, first=30):
        def loop():
            if self.stop.wait(first):
                return
            while not self.stop.is_set():
                if self.state.get(name, '').startswith('run'):
                    try:
                        ok, note = fn()
                    except Exception as e:
                        ok, note = False, 'exception: %s' % e
                    if ok:
                        self.hostpass[name] = self.hostpass.get(name, 0) + 1
                    else:
                        self.hostfail[name] = self.hostfail.get(name, 0) + 1
                        self.fail(name, note)
                    if note:
                        self.log('%s: %s' % (name, note))
                if self.stop.wait(secs):
                    return
        threading.Thread(target=loop, daemon=True).start()

    STALL = 15      # seconds without a byte moved before a transfer is a failure
    GIVEUP = 180    # seconds without a byte before it is abandoned

    def push(self, addr, mb, name):
        """mb MB into the board (port 8702) and 64 MB out of it (8703). A transfer
        that moves nothing for STALL seconds fails, but is followed until it moves
        again or GIVEUP passes, so the record says where it stopped, for how long,
        and what each end's TCP said about it."""
        lk = self.hres.take('jetson-nic')
        if self.fsgo and name == self.fsdriver and time.time() >= self.fsnext:
            self.fsnext = time.time() + self.iv['fs_every'] - 120
            threading.Timer(1.5, self.sayfsgo).start()
        st = {'phase': 'connect in', 'bytes': 0, 'snap': None, 'last': time.time(), 'lastb': 0, 'stalled': 0, 'stallb': 0}
        stalls = []
        def progress():
            # a stall is less than a MB moved in STALL seconds (a peer's trickle is no progress)
            t = time.time(); w = t - st['last']
            if st['bytes'] - st['lastb'] >= (1 << 20):
                if st['stalled']:
                    stalls.append((st['phase'], st['stallb'], w)); st['stalled'] = 0
                st['last'], st['lastb'] = t, st['bytes']
            elif w >= self.STALL and not st['stalled']:
                st['stalled'] = 1; st['stallb'] = st['bytes']
                if st['snap'] is None:
                    st['snap'] = self.stallsnap(addr, cur[0], '%s, %.0f s at byte %d' % (st['phase'], w, st['bytes']))
            if w >= self.GIVEUP:
                stalls.append((st['phase'], st['stallb'], w))
                raise TimeoutError('under 1 MB moved in %.0f s in %s at byte %d' % (w, st['phase'], st['bytes']))
        def phase(p, sock):
            if st['stalled']:
                stalls.append((st['phase'], st['stallb'], time.time() - st['last'])); st['stalled'] = 0
            st['phase'] = p; cur[0] = sock; st['last'], st['lastb'] = time.time(), st['bytes']
        cur = [None]
        def watch(op, p, sock):
            if p != st['phase'] or sock is not cur[0]:
                phase(p, sock)
            while True:
                try:
                    r = op()
                    break
                except socket.timeout:
                    progress()
            return r
        def connect(sock, a):
            # a connect not answered in the socket's second is still going: a
            # second connect() on it is EALREADY, which was taken for a failed
            # transfer whenever a SYN was lost (two in an hour on the Zero)
            e = sock.connect_ex(a)
            if e in (0, errno.EISCONN):
                return
            if e in (errno.EINPROGRESS, errno.EALREADY, errno.EAGAIN, errno.EWOULDBLOCK):
                raise socket.timeout()
            raise OSError(e, os.strerror(e))
        try:
            c = socket.socket(socket.AF_INET, socket.SOCK_STREAM); c.settimeout(1)
            watch(lambda: connect(c, (addr, 8702)), 'connect in', c)
            data = memoryview(b'\xa5' * (1 << 20)); total = mb << 20; t0 = time.time()
            while st['bytes'] < total:
                off = st['bytes'] % len(data); end = min(len(data), off + total - st['bytes'])
                st['bytes'] += watch(lambda: c.send(data[off:end]), 'send', c); progress()
            c.shutdown(socket.SHUT_WR)
            try:
                watch(lambda: c.recv(1), 'close in', c)
            except (TimeoutError, OSError):
                pass
            c.close(); rin = mb * 8 / (time.time() - t0)
            phase('between', None); st['bytes'] = 0
            c = socket.socket(socket.AF_INET, socket.SOCK_STREAM); c.settimeout(1)
            watch(lambda: connect(c, (addr, 8703)), 'connect out', c)
            t0 = time.time()
            while True:
                b = watch(lambda: c.recv(1 << 20), 'recv', c)
                if not b:
                    break
                st['bytes'] += len(b); progress()
            c.close(); n = st['bytes']; rout = n * 8 / (time.time() - t0) / 1e6
            phase('done', None)
        except Exception as e:
            note = 'exception: %s (in %s at byte %d)' % (e, st['phase'], st['bytes'])
            return False, self.stallnote(note, stalls, st['snap'])
        finally:
            self.hres.give(lk)
        self.rates.setdefault(name, []).append((rin, rout))
        note = 'in %d MB at %.1f Mbit/s, out %d MB at %.1f Mbit/s' % (mb, rin, n >> 20, rout)
        if stalls:
            return False, self.stallnote(note, stalls, st['snap'])
        return True, note

    def stallnote(self, note, stalls, snap):
        for phase, at, w in stalls:
            note += '; stalled %.1f s in %s at byte %d, then %s' % (w, phase, at, 'moved again' if w < self.GIVEUP else 'abandoned')
        if snap:
            note += '\n' + snap + self.stallsnap(None, None, 'after')
        return note

    def stallsnap(self, addr, sock, when):
        """both ends' view of a stalled transfer: the host's socket (ss -ti), the
        board's conversations on the sink ports and its TCP counters"""
        out = ['--- %s (%s)' % (when, now())]
        if sock is not None:
            try:
                lp = sock.getsockname()[1]
                r = subprocess.run(['ss', '-tinmoe', 'sport', '=', ':%d' % lp], capture_output=True, text=True, timeout=10)
                out.append('host: ' + r.stdout.strip())
            except Exception as e:
                out.append('host: %s' % e)
        t0 = time.time()
        try:
            b = self.sh("{for d in /net/tcp/[0-9]* {echo $d `{cat $d/local} `{cat $d/remote} `{cat $d/status}}} | grep '!870[23] '",
                        'cat /net/tcp/stats', 'cat /net/ipifc/*/status', limit=60)
            out.append('board (console answered in %.1f s):\n%s' % (time.time() - t0, b.strip()))
        except Exception as e:
            out.append('board: no answer in %.0f s: %s' % (time.time() - t0, e))
        return '\n'.join(out) + '\n'

    def sayfsgo(self):
        """the file-system loads' word to go, 1.5 s into a push"""
        try:
            self.sh('; '.join('echo > /tmp/soak/%s/go' % n for n in self.fsgo), limit=20)
        except Exception as e:
            self.log('fs go: %s' % e)

    def h_video(self):
        """the board's feed through videnc, read as JPEG by vidjpeg in the Jetson's
        emulator over Ethernet, as a live viewer reads it"""
        secs = 300; n = 'soakvid%d' % os.getpid()
        cmd = ("load std; mkdir -p /tmp/%s/pv /tmp/%s/vj; mount -A 'tcp!%s!8704' /tmp/%s/pv && "
               "mount {vidjpeg /tmp/%s/pv/0} /tmp/%s/vj && /dis/tests/feedrate.dis /tmp/%s/vj/0 %d; echo halt > /dev/sysctl") % (
               n, n, self.info.addr, n, n, n, n, secs)
        try:
            r = subprocess.run([os.path.join(TREE, 'emu', 'Linux', 'o.emu'), '-c1', '-r' + os.path.normpath(TREE), '/dis/sh.dis', '-c', cmd],
                               capture_output=True, text=True, timeout=secs + 120, stdin=subprocess.DEVNULL)
            text = r.stdout + r.stderr
        except subprocess.TimeoutExpired as e:
            text = 'timed out after %d s: %s' % (secs + 120, (e.stdout or b'')[-200:])
        finally:
            shutil.rmtree(os.path.join(TREE, 'tmp', n), ignore_errors=True)
        m = re.search(r'frames=(\d+) secs=([\d.]+) fps=([\d.]+) missed=(\d+)', text)
        if not m:
            return False, 'no reading: ' + ' '.join(l for l in text.splitlines() if 'sdl3' not in l)[-300:]
        self.vfps.setdefault('remote', []).append((float(m.group(3)), int(m.group(4))))
        return int(m.group(1)) >= 2 * secs, m.group(0)

    def h_net(self):
        return self.push(self.info.addr, self.iv['net_mb'], 'net')

    def tcpconvs(self):
        # open conversations: /net/tcp lists every one ever allocated, Closed ones included
        out = self.sh("cat /net/tcp/[0-9]*/status >[2] /dev/null | grep -v '^Closed' | wc -l", limit=30)
        m = re.search(r'(\d+)', out)
        return int(m.group(1)) if m else -1

    def h_churn(self):
        before = self.tcpconvs()
        n = self.iv['churn']; bad = 0
        why = {}    # each error's text, counted: a timeout is the air's, a reset the board's
        for i in range(n):
            try:
                c = socket.create_connection((self.info.addr, 8702), timeout=5); c.sendall(b'x'); c.close()
            except OSError as e:
                bad += 1; why[str(e)] = why.get(str(e), 0) + 1
        half = []
        for i in range(self.iv['half']):
            try:
                half.append(socket.create_connection((self.info.addr, 8702), timeout=5))
            except OSError as e:
                bad += 1; why[str(e)] = why.get(str(e), 0) + 1
        self.stop.wait(60)
        for c in half:
            try:
                c.close()
            except OSError:
                pass
        self.stop.wait(90)
        after = self.tcpconvs()
        self.churnres.append((before, after, bad))
        grew = after - before
        ok = bad == 0 and grew <= 4
        res = '%d connects, %d half-open held 60 s, %d refused; board conversations %d -> %d' % (n, len(half), bad, before, after)
        if why:
            res += ' (' + '; '.join('%dx %s' % (k, e) for e, k in sorted(why.items())) + ')'
        return ok, res

    def h_latency(self):
        r = subprocess.run(['ping', '-q', '-c', '5', '-i', '0.2', '-W', '2', self.info.addr], capture_output=True, text=True)
        m = re.search(r'= [\d.]+/([\d.]+)/([\d.]+)', r.stdout); l = re.search(r'(\d+)% packet loss', r.stdout)
        if m:
            self.lat.append((float(m.group(1)), float(m.group(2)), int(l.group(1)) if l else 0))
        return (m is not None and (not l or l.group(1) != '100')), ''

    VMSTRESS = re.compile(r'vmstress: (\d+)s starts (\d+) startfail (\d+) done (\d+) bursts (\d+) burstfail (\d+) '
                          r'kills (\d+) killfail (\d+) traffic ok (-?\d+) bad (-?\d+)')

    def h_vmstress(self):
        """vmstress's own minute report, from its held session: one must have
        come, its traffic grown since the last look, and no failure count risen.
        A session at a prompt after a usage message stayed 'held' for a whole run."""
        try:
            text = open(os.path.join(self.dir, 'held-vmstress.txt'), 'rb').read().decode(errors='replace')
        except OSError:
            text = ''
        if 'usage: vmstress' in text:
            return False, 'vmstress refused its arguments: ' + text.strip().splitlines()[-1][:200]
        reps = self.VMSTRESS.findall(text)
        if not reps:
            return False, 'no report from vmstress yet'
        r = [int(x) for x in reps[-1]]
        prev, self.vmlast = getattr(self, 'vmlast', None), r
        fails = {'startfail': r[2], 'burstfail': r[5], 'killfail': r[7], 'bad': r[9]}
        note = 'ok %d bad %d starts %d kills %d' % (r[8], r[9], r[1], r[6])
        if prev is not None:
            # A vmstress built before its counts were big wraps them at
            # 2^31 (a Pi 5 passed it in 19 h, 2026-12-02); read across
            # the wrap, so a count that went negative is not traffic stopped.
            if (r[8] - prev[8]) % 2**32 in range(1, 2**31):
                pass
            else:
                return False, 'vmstress traffic stopped: %s' % note
            risen = [k for k, i in (('startfail', 2), ('burstfail', 5), ('killfail', 7), ('bad', 9)) if r[i] > prev[i]]
            if risen:
                return False, 'vmstress %s rose: %s' % (', '.join(risen), note)
        elif any(fails.values()):
            return False, 'vmstress failures: %s' % note
        return True, note

    def h_wifi(self):
        return self.push(self.wifiaddr, 32, 'wifi')

    def h_usbnet(self):
        lk = self.hres.take('usb-gadget')
        try:
            return self.push(self.usbaddr, 32, 'usbnet')
        finally:
            self.hres.give(lk)

    def btquiet(self, on):
        """the board's bt-scan loop held off while a Jetson round runs, and
        an inquiry already under way let finish (it is 10 s, bt9p's scan
        default). On the Zero 2 W of 2026-12-31 a 512 KB RFCOMM echo failed
        4 rounds in 10 beside the scan loop and none in 10 without it, the
        link dropped about 21 s in (supervision timeout) or never made: the
        load measured the scan, not the link. The scan load still runs, and
        its passes are counted, between the rounds."""
        if self.state.get('bt-scan') != 'run':
            return
        try:
            if on:
                self.sh('echo 1 > /tmp/soak/btquiet')
                time.sleep(12)
            else:
                self.sh('rm -f /tmp/soak/btquiet')
        except OSError:
            pass

    def btpeer(self):
        """the Bluetooth peer the bt loads run from: --bt-host over ssh
        (paired with the board, l2ping by sudo -n), else this host's hci0"""
        h = self.a.bt_host
        if not h:
            return (os.path.exists('/sys/class/bluetooth/hci0'), "the Jetson's hci0")
        try:
            r = subprocess.run(['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', h,
                                'test -e /sys/class/bluetooth/hci0 && sudo -n true && echo PEEROK'],
                               capture_output=True, text=True, timeout=30)
            ok = 'PEEROK' in r.stdout
        except (OSError, subprocess.TimeoutExpired):
            ok = False
        return (ok, '%s over ssh: hci0 and sudo -n' % h if ok else '%s over ssh: not reachable, or no hci0 or sudo -n' % h)

    def btlock(self):
        # the peer's radio, one round at a time, whichever session asks
        return self.hres.take('hci0' if not self.a.bt_host else 'hci0@' + self.a.bt_host)

    def btrun(self, argv, timeout):
        if self.a.bt_host:
            argv = ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', self.a.bt_host] + argv
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout)

    def h_bt(self):
        lk = self.btlock()
        self.btquiet(True)
        try:
            argv = ['l2ping', '-i', 'hci0', '-c', '20', '-t', '5', self.info.bdaddr]
            r = self.btrun((['sudo', '-n'] if self.a.bt_host else []) + argv, 180)
        finally:
            self.btquiet(False)
            self.hres.give(lk)
        m = re.search(r'(\d+) sent, (\d+) received', r.stdout + r.stderr)
        ok = bool(m) and m.group(1) == m.group(2)
        return ok, 'l2ping %s' % (('%s/%s answered' % (m.group(2), m.group(1))) if m else (r.stdout + r.stderr).strip()[-80:])

    def h_btdata(self):
        """BTDATA_KB of a pattern to the board's RFCOMM echo, read back and
        compared; the writer and reader run at once, as a link is used. From
        the Bluetooth peer: here, or --bt-host with BTECHO sent over ssh"""
        lk = self.btlock()
        self.btquiet(True)
        try:
            if not self.a.bt_host:
                g = {}
                exec(BTECHO, g)
                return g['btecho'](self.info.bdaddr, BTDATA_CH, BTDATA_KB)
            prog = BTECHO + 'print(json.dumps(btecho(%r, %d, %d)))\n' % (self.info.bdaddr, BTDATA_CH, BTDATA_KB)
            try:
                r = subprocess.run(['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', self.a.bt_host, 'python3', '-'],
                                   input=prog, capture_output=True, text=True, timeout=700)
            except subprocess.TimeoutExpired:
                return False, 'rfcomm echo from %s: no answer in 700 s' % self.a.bt_host
            try:
                ok, note = json.loads(r.stdout.strip().splitlines()[-1])
            except (ValueError, IndexError):
                return False, 'rfcomm echo from %s: %s' % (self.a.bt_host, (r.stdout + r.stderr).strip()[-160:])
            return bool(ok), note
        finally:
            self.btquiet(False)
            self.hres.give(lk)

    def h_hci(self):
        """hci(3)'s status: no error count risen since the last look, framing
        not lost, the device still open, and traffic while bt-scan scans"""
        out = self.sh("cat '#H/hci0/status'", limit=30)
        st = {m.group(1): m.group(2) for m in re.finditer(r'^(\w+) (\S+)$', out, re.M)}
        if 'rx' not in st:
            return False, 'no status from #H/hci0: ' + out.strip()[-120:]
        c = {k: int(v) for k, v in st.items() if v.isdigit()}
        prev, self.hcilast = getattr(self, 'hcilast', None), c
        note = 'rx %d tx %d baud %s' % (c['rx'], c['tx'], st.get('baud', '?'))
        bad = []
        if c.get('lost'):
            bad.append('framing lost')
        if c.get('open') == 0:
            bad.append('data not open (bt9p gone?)')
        if prev is None:
            bad += ['%s %d' % (k, c[k]) for k in HCIBAD if k != 'resets' and c.get(k)]
        else:
            bad += ['%s %d->%d' % (k, prev.get(k, 0), c[k]) for k in HCIBAD if c.get(k, 0) > prev.get(k, 0)]
            if c['rx'] <= prev['rx'] and self.state.get('bt-scan') == 'run':
                bad.append('nothing received in 2 min with bt-scan running')
        if bad:
            return False, '%s: %s' % (', '.join(bad), note)
        return True, note

    def h_console(self):
        mark = 'chk%d' % int(time.time())
        log = self.info.caplog(); off = os.path.getsize(log)
        Serial(self.info)._type('echo x-%s | tr x y' % mark)
        # a line idle for an hour can take several seconds to answer (5 s was too short)
        t0 = time.time(); got = ''
        while time.time() - t0 < 30 and 'y-' + mark not in got:
            time.sleep(2)
            with open(log, errors='replace') as f:
                f.seek(off); got = f.read()
        full = len(re.findall(r'kbd: input queue full', got))
        return ('y-' + mark in got), ('serial shell runs commands' if 'y-' + mark in got else 'SERIAL SHELL DOES NOT RUN COMMANDS') + (' (input queue full x%d)' % full if full else '')

    def holdhost(self, name, cmd):
        """a board command held on its own console session for the run"""
        #
        # One instance a load, whatever happens to its session. A held
        # command's loops run in the background and outlive the session:
        # on 2026-12-04 03:13 every held session of a Zero's run dropped at
        # once, each was held again, and from then on the board ran every
        # held load twice -- 75 more processes, the video load at 1.5 fps
        # and 1274 failures, vmstress, fs and net starved, for 13 hours.
        # So each instance runs in a process group of its own, recorded on
        # the board, and the next one first kills every process of the
        # group the last recorded, by pid: the run's own processes only.
        #
        #
        # That reaches what runs in VM 0 under the session (the network
        # sinks' listeners). The loads in other Dis VMs (vm N sh ...) are in
        # no group of VM 0's: each instance writes a new token (its pid) to
        # /tmp/soak/held/<name>, and their loops run only while the token
        # is theirs (soakd.sh's run; live() below), so the last instance's
        # stop at their next turn. $old is the last instance's token.
        #
        # kill(1), not "echo kill > /prog/$p/ctl": a process ps listed that
        # has gone by the time its ctl is opened makes the redirection fail,
        # and a failed redirection ends the whole command line, in "or" and
        # in @{} as well: half the re-held sessions ended so, at once
        # (2026-12-04). kill(1) says so and the line goes on.
        prologue = ("mkdir -p /tmp/soak/held >[2] /dev/null; "
                    "old = `{cat /tmp/soak/held/%s >[2] /dev/null}; "
                    "for(k in $old) "
                    "{for(p in `{ps | awk '$2 == '^$k^' {print $1}'}) {kill $p >[2] /dev/null}}; "
                    "pctl newpgrp; g = ${pid}; echo $g > /tmp/soak/held/%s; " % (name, name))
        def keep():
            while not self.stop.is_set():
                try:
                    c = self.cons.hold('load std; ' + prologue + cmd)
                    self.log('%s: held' % name)
                    c.settimeout(60)
                    # what the session prints (a loop's shell error among it) is kept
                    held = open(os.path.join(self.dir, 'held-%s.txt' % name), 'ab', 0)
                    why = 'the board closed it (end of file)'
                    while not self.stop.is_set():
                        try:
                            b = c.recv(65536)
                            if not b:
                                break
                            held.write(b)
                        except socket.timeout:
                            pass
                except OSError as e:
                    why = 'host socket error: %s' % e
                if not self.stop.is_set():
                    self.log('%s: session down (%s); again in 60 s' % (name, why))
                    #
                    # Every held session of a run dropped at once on
                    # 2026-12-04 03:13, with the board answering the samples
                    # throughout, and nothing said why. What the board's TCP
                    # had then goes beside the failure records.
                    #
                    try:
                        out = self.sh("for(c in /net/tcp/[0-9]*) {echo $c `{cat $c/status} `{cat $c/remote >[2] /dev/null}}",
                                      'cat /net/tcp/stats >[2] /dev/null', limit=30)
                        with open(os.path.join(self.dir, 'held-drop-%s-%s.txt' % (name, time.strftime('%H%M%S'))), 'w') as f:
                            f.write('%s\n%s\n' % (why, out))
                    except Exception as e:
                        self.log('%s: board TCP state at the drop: %s' % (name, e))
                    self.stop.wait(60)
        threading.Thread(target=keep, daemon=True).start()

    # samplers -----------------------------------------------------------
    def sample(self, n):
        # BOARDTIME is read near the start of this batch; the batch's slow
        # commands after it took up to ~20 s on a loaded Zero (2026-11-26),
        # so the drift is taken against when the batch was sent, not when it
        # came back
        sent = time.time()
        out = self.sh('cat /dev/memory', 'ftest -e /tmp/soak/run && echo RUNNING',
                      "echo PROCS `{ls /prog | wc -l}; echo TCPCONV `{cat /net/tcp/[0-9]*/status >[2] /dev/null | grep -v '^Closed' | wc -l}; echo BOARDTIME `{date -n}",
                      "ls -l /dev/bootimage", "cat '#P/cputemp' '#P/throttled' >[2] /dev/null",
                      'for(f in /tmp/soak/*/ticks) {echo `{cat $f >[2] /dev/null} $f}',
                      "{for(f in /tmp/soak/*/runs) {echo `{cat $f >[2] /dev/null} $f}} | sed 's/runs$/RUNS/'",
                      'ls /tmp/soak/*/fail-* >[2] /dev/null', 'cat /tmp/soak/video/out >[2] /dev/null', limit=60)
        pools = {m.group(7): (int(m.group(1)), int(m.group(3))) for m in
                 re.finditer(r'^\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+\d+\s+(main|heap|image)\s*$', out, re.M)}
        # a count read while its loop rewrites it is missing; the last one read stands
        self.ticks = ticks = dict(getattr(self, 'ticks', {}), **{m.group(2): int(m.group(1)) for m in re.finditer(r'^(\d+) /tmp/soak/([\w-]+)/ticks', out, re.M)})
        self.runs = dict(getattr(self, 'runs', {}), **{m.group(2): int(m.group(1)) for m in re.finditer(r'^(\d+) /tmp/soak/([\w-]+)/RUNS', out, re.M)})
        size = re.search(r' (\d+) [A-Z][a-z][a-z] .*bootimage', out)
        temp = re.findall(r'^(\d+\.\d+)', out, re.M)
        thr = re.search(r'^(0x[0-9a-fA-F]+) ', out, re.M)   # '#P/throttled': the firmware's flag word
        running = 'RUNNING' in out
        g = lambda k: (re.search(k + r' (\d+)', out) or [None, ''])[1]
        bt = g('BOARDTIME'); drift = '%d' % (int(bt) - int(sent)) if bt else ''
        lat = self.lat[-1] if self.lat else ('', '', '')
        self.samples.write('%s\t%d\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' % (
            now(), int(time.time() - self.t0),
            pools.get('main', ('', ''))[0], pools.get('heap', ('', ''))[0], pools.get('image', ('', ''))[0],
            size.group(1) if size else '', temp[0] if temp else '', json.dumps(ticks),
            g('PROCS'), g('TCPCONV'), drift, lat[0], lat[1], thr.group(1) if thr else ''))
        self.samples.flush()
        v = re.search(r'^frames=(\d+) secs=([\d.]+) fps=([\d.]+) missed=(\d+).*$', out, re.M)
        if v and v.group(0) != self.vlast:
            self.vlast = v.group(0); self.vfps.setdefault('board', []).append((float(v.group(3)), int(v.group(4))))
        fails = re.findall(r'(/tmp/soak/[\w-]+/fail-\d+)', out)
        for f in fails:
            body = self.sh('cat %s' % f, 'rm %s' % f)
            name = f.split('/')[3]
            self.fail(name, body.strip()[-2000:])
        return pools, size.group(1) if size else None, running, ticks

    def memtags(self, tag):
        if not self.res.get('memtags', (False,))[0]:
            return
        out = self.sh('cat /dev/memtags', limit=90)
        open(os.path.join(self.dir, 'memtags', '%s.txt' % tag), 'w').write(out)

    def fail(self, name, text):
        # every failure is counted; the first 50 of each load are kept whole
        self.failcount[name] = self.failcount.get(name, 0) + 1
        if self.failcount[name] > 50:
            return
        d = os.path.join(self.dir, 'fails'); os.makedirs(d, exist_ok=True)
        open(os.path.join(d, '%s-%03d.txt' % (name, self.failcount[name] - 1)), 'w').write('%s\n%s\n' % (now(), text))

    def serialscan(self):
        """alarm lines (panics) and complaints on the serial capture since the start"""
        if not self.ser:
            return []
        bad = []; self.complaints = {}
        t0 = time.strftime('%H:%M:%S', time.localtime(self.t0)); d0 = time.strftime('%Y-%m-%d', time.localtime(self.t0))
        for log in sorted(glob.glob(self.info.capdir + '/2*.log')):
            if os.path.basename(log)[:10] < d0:
                continue
            first = os.path.basename(log)[:10] == d0
            for l in open(log, errors='replace'):
                if first and l[:8] < t0:
                    continue
                if 'soak flood' in l:
                    continue
                if re.search(ALARMS, l) and 'exception path' not in l:
                    bad.append(l.strip())
                m = re.search(COMPLAINTS, l)
                if m:
                    self.complaints[m.group(0)] = self.complaints.get(m.group(0), 0) + 1
        return bad

    # batteries ------------------------------------------------------------
    def batteries(self, when):
        for bat, args in (('ethernet', ['--frag-via', 'minipc']), ('bluetooth', ['--bdaddr', self.info.bdaddr or '']), ('gpio', [])):
            if bat == 'bluetooth' and not (self.res['bt'][0] and self.info.bdaddr):
                why = self.res['bt'][1] if not self.res['bt'][0] else 'no Bluetooth address in ~/pitools/boards'
                self.log('battery %s %s: skipped (%s)' % (bat, when, why)); continue
            out = os.path.join(self.dir, 'battery-%s-%s.txt' % (bat, when))
            lk = self.hres.take('hci0') if bat == 'bluetooth' else None
            try:
                # 10 min each: the GPIO battery hung to its limit on the Pi 4 (2026-11-07,
                # edge events never reported), and a hung battery should not eat the run
                rc = subprocess.call(['python3', '-u', os.path.join(ACCEPT, bat + '.py'), '--board', self.info.addr] + args,
                                     stdout=open(out, 'w'), stderr=subprocess.STDOUT, timeout=600 if bat == 'gpio' else 1200)
            except subprocess.TimeoutExpired:
                rc = -1
            finally:
                self.hres.give(lk)
            summ = [l.strip() for l in open(out) if l.startswith('Passed')]
            self.batt[(bat, when)] = summ[0] if summ else 'rc=%d' % rc
            self.log('battery %s %s: %s' % (bat, when, self.batt[(bat, when)]))

    # main ------------------------------------------------------------------
    def main(self):
        a = self.a
        self.connect()
        out = self.sh('ls -l /dev/bootimage', 'sha1sum /dev/bootimage', limit=90)
        m = re.search(r'([0-9a-f]{40})', out); s = re.search(r' (\d+) [A-Z][a-z][a-z] .*bootimage', out)
        self.kernel = (s.group(1) if s else '?', m.group(1) if m else '?')
        stamp = time.strftime('%Y%m%d-%H%M')
        self.dir = os.path.join(SOAKHOME, 'runs', '%s-%s-%s' % (self.info.name, stamp, self.kernel[1][:8]))
        os.makedirs(os.path.join(self.dir, 'memtags'), exist_ok=True)
        self.log = Log(os.path.join(self.dir, 'soak.log'))
        self.samples = open(os.path.join(self.dir, 'samples.tsv'), 'a')
        self.samples.write('time\tsecs\tmain\theap\timage\tbootimage\ttemp\tticks\tprocs\ttcpconv\tclockdrift\trtt_avg\trtt_max\tthrottled\n')
        self.hres = HostRes(self.info.name, self.log)
        self.failcount = {}; self.batt = {}
        self.outages = []	# (start, end) of each span the board's network did not answer
        self.log('soak %s: kernel %s bytes sha1 %s; driven over %s; serial %s; options: %s' % (
            self.info.name, self.kernel[0], self.kernel[1], 'network console' if self.cons else 'serial',
            'captured' if self.ser else 'none', self.options()))
        self.log('intensity: ' + ' '.join('%s=%s' % kv for kv in sorted(self.iv.items())))
        if a.card:
            r = subprocess.run(['python3', os.path.join(ACCEPT, 'card.py'), '--board', self.info.addr,
                                '--root', os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')],
                               capture_output=True, text=True, timeout=1800)
            open(os.path.join(self.dir, 'card.txt'), 'w').write(r.stdout + r.stderr)
            summ = [l for l in (r.stdout).splitlines() if l.startswith('Passed')]
            self.log('card against this tree: %s' % (summ[0] if summ else 'rc=%d' % r.returncode))
        if a.dry:
            r = self.res = self.probe()
            sel = [l for l in LOADS if (not a.loads or l['name'] in a.loads) and l['name'] not in a.skip]
            for l in sel:
                miss = self.gate(l, r)
                self.log('load %-10s %s%s' % (l['name'], 'RUN ' if not miss else 'SKIP',
                         '' if not miss else '  (' + '; '.join(r.get(n, (0, n))[1] for n in miss) + ')'))
            self.log('dry run: nothing was changed on the board (no clock set, no jig driven, no TLS server, no loops)')
            print(self.soakd_text([l for l in sel if l['board'] and not self.gate(l, r)]))
            return
        # leftovers of an earlier run
        self.sh('rm -f /tmp/soak/run', limit=20); time.sleep(110)
        # an earlier run's video listener, if that run did not get to its teardown
        self.sh("ftest -e /tmp/soak/video/lpid && {p = `{cat /tmp/soak/video/lpid}; echo killgrp > /prog/$p/ctl} >[2] /dev/null", limit=20)
        self.sh('rm -rf /tmp/soak', 'mkdir -p /tmp/soak', limit=30)
        r = self.probe()
        if not r['clock'][0]:
            self.setclock(); self.log('board clock was %s; set from the Jetson' % r['clock'][1])
        self.probejig()
        try:
            self.tlsserver()
        except Exception as e:
            self.log('TLS server not started: %s' % e)
        self.res = r = self.probe()
        open(os.path.join(self.dir, 'resources.json'), 'w').write(json.dumps(r, indent=1))
        sel = [l for l in LOADS if (not a.loads or l['name'] in a.loads) and l['name'] not in a.skip]
        for l in sel:
            miss = self.gate(l, r)
            self.state[l['name']] = 'run' if not miss else 'skip: ' + '; '.join(r.get(n, (0, n))[1] for n in miss)
            self.log('load %-9s %s%s' % (l['name'], 'RUN ' if not miss else 'SKIP', '' if not miss else '  (' + self.state[l['name']][6:] + ')'))
        if self.stop.is_set():
            self.log('stopped during setup (SIGTERM)'); return
        if a.batteries:
            self.batteries('before')
        if self.stop.is_set():
            self.log('stopped during setup (SIGTERM)'); return
        self.memtags('start')
        self.loopsvm = self.choosevm()
        self.log('board loops in VM %d%s' % (self.loopsvm, '' if self.loopsvm else ' (with the sink and the samplers)'))
        # the board loops, held by one session
        board = [l for l in sel if l['board'] and self.state[l['name']] == 'run']
        self.soakd(board)
        # The network sink and source stay in VM 0 with the samplers; the stress
        # loops go to VM 1 when the board has one that sees what they need. In
        # VM 0 the loops share its interpreter with the sink and cut a Pi 4's
        # inbound rate from ~920 to ~150 Mbit/s (infernode-e5's bisection,
        # 2026-11-08), so a push measured beside them measures the loops.
        sinks = ("listen -A 'tcp!*!8702' {cat > /dev/null} &; listen -A 'tcp!*!8703' {zeros 65536 1024} &; "
                 "%swhile %s {sleep 30}; %s" % (waitrun(), live('sinks'), endlisten()))
        if self.loopsvm:
            loops = 'vm %d sh /tmp/soak/soakd.sh soakd $old; while %s {sleep 30}' % (self.loopsvm, live('soakd'))
        else:
            loops = 'sh /tmp/soak/soakd.sh soakd $old'
        if self.cons:
            self.holdhost('sinks', sinks)
            if self.state.get('bt-data') == 'run':
                # bt9p answers connections only while connectable; the echo
                # is cat, as the network sink's is
                self.holdhost('bt-echo', "echo connectable on > /net/bt/ctl; echo pairable on > /net/bt/ctl; "
                              "listen -A 'bt!*!rfcomm%d' {cat} &; %swhile %s {sleep 30}; %s" % (BTDATA_CH, waitrun(), live('bt-echo'), endlisten()))
            self.holdhost('soakd', loops)
            if getattr(self, 'vm0loads', False):
                self.holdhost('soakd0', 'sh /tmp/soak/soakd0.sh soakd0 $old')
        else:
            # over serial: no held sessions, so no instances to tell apart
            plain = "{ftest -e /tmp/soak/run}"
            self.drv.hold(sinks.replace(live('sinks'), plain).replace('; ' + endlisten(), '').replace(waitrun(), ''))
            if self.loopsvm:
                self.drv.hold('vm %d sh /tmp/soak/soakd.sh; while %s {sleep 30}' % (self.loopsvm, plain))
            else:
                self.drv.hold('sh /tmp/soak/soakd.sh')
            if getattr(self, 'vm0loads', False):
                self.drv.hold('sh /tmp/soak/soakd0.sh')
        time.sleep(20)
        # host loads
        st = lambda n: self.state.get(n, '') == 'run'
        # the push the file-system cycles begin inside: Wi-Fi's lasts longest
        self.fsgo = [n for n in ('kfs', 'gefs') if st(n)]
        self.fsdriver = 'wifi' if st('wifi') else 'net'
        self.fsnext = 0
        if st('net'): self.every(self.iv['net_every'], self.h_net, 'net', first=60)
        if st('churn'): self.every(600, self.h_churn, 'churn', first=240)
        if st('latency'): self.every(60, self.h_latency, 'latency', first=20)
        if st('wifi'): self.every(600, self.h_wifi, 'wifi', first=180)
        if st('usbnet'): self.every(600, self.h_usbnet, 'usbnet', first=300)
        if st('bt'): self.every(600, self.h_bt, 'bt', first=420)
        if st('bt-data'): self.every(600, self.h_btdata, 'bt-data', first=120)
        if st('hci'): self.every(120, self.h_hci, 'hci', first=90)
        if st('console'): self.every(3600, self.h_console, 'console', first=600)
        if st('video-remote'): self.every(1800, self.h_video, 'video-remote', first=900)
        if st('vm'):
            va, vb = (2, 3) if self.loopsvm == 1 else (1, 2)
            jb = ownsh('vm', 'while %s {jitbench > /dev/null}' % live('vm'))
            self.holdhost('vm', "vm %d sh -c '%s'; vm %d sh -c '%s'; while %s {sleep 30}" % (va, jb, vb, jb, live('vm')))
        if st('vmstress'):
            # vmstress(1) runs until DIR/stop exists: made when the run file
            # goes, so its roles in the other VMs are killed by vmstress itself
            # a new instance stops the last one's vmstress (its stop file),
            # waits for it, and starts its own; an instance no longer the
            # current one leaves the stop file alone at its end
            self.holdhost('vmstress', 'if {! ~ $#old 0} {echo stop > /tmp/soak/vs/stop >[2] /dev/null; sleep 20}; '
                          'rm -f /tmp/soak/vs/stop; vmstress run /tmp/soak/vs & '
                          'while %s {sleep 30}; '
                          'if {~ `{cat /tmp/soak/held/vmstress >[2] /dev/null} $g} {echo stop > /tmp/soak/vs/stop}; sleep 15' % live('vmstress'))
            self.every(300, self.h_vmstress, 'vmstress', first=240)
        if st('flood'):
            def flood():
                while not self.stop.is_set():
                    try:
                        c = self.cons.open(); c.sendall(b"cat > '#c/cons'\n"); c.settimeout(None); i = 0
                        while not self.stop.is_set():
                            c.sendall(''.join(('soak flood %08d ' % (i + k)).ljust(79, 'x') + '\n' for k in range(50)).encode()); i += 50
                        c.close()
                    except OSError:
                        self.stop.wait(30)
            threading.Thread(target=flood, daemon=True).start()
        # the watch
        end = self.t0 + a.hours * 3600; n = 0; miss = 0; nexttags = time.time() + 3600; alarm = None
        first = None
        #
        # A board that stops answering is an outage before it is an alarm:
        # a Zero 2 W's only link is Wi-Fi, and a home router's Wi-Fi went
        # for 79 min and came back (2026-12-01) with the board rejoining by
        # itself; the run gave up three minutes in, losing a day's soak to
        # the router. So the run waits --outage-max minutes for it, logs the
        # span, and goes on: what the board did meanwhile is checked when it
        # answers (the run file is still there, the kernel the same).
        #
        outage = None
        outmax = a.outage_max * 60
        while time.time() < end and not alarm and not self.stop.is_set():
            self.stop.wait(60); n += 1
            try:
                pools, size, running, ticks = self.sample(n); miss = 0
                if outage is not None:
                    self.outages.append((outage, time.time()))
                    self.log('OUTAGE over: the board answers again after %.0f min' % ((time.time() - outage) / 60))
                    outage = None
                if first is None:
                    first = pools
                if size and size != self.kernel[0]:
                    alarm = 'the running kernel changed size (%s, was %s): a reboot fell back' % (size, self.kernel[0])
                elif not running:
                    alarm = '/tmp/soak/run is gone: the board rebooted or the loops were stopped'
            except Exception as e:
                miss += 1; self.log('sample failed (%d in a row): %s' % (miss, e))
                if miss >= 3 and outage is None:
                    outage = time.time() - 3 * 60
                    self.log('OUTAGE: the board has not answered three samples; waiting up to %d min for it' % a.outage_max)
                if outage is not None and time.time() - outage > outmax:
                    alarm = 'the board has not answered for %d min' % ((time.time() - outage) / 60)
            bad = self.serialscan()
            if bad:
                alarm = 'serial: ' + bad[0]
            #
            # The Jetson's own address, from the router's DHCP: it moved from
            # .151 to .116 at 03:12 on 2026-12-04 (NetworkManager's renewal
            # got a new lease), and every held session, bound to the old
            # one, dropped a minute later. tls-live's certificate and the
            # board's dial name the address the run began with.
            #
            ja = jetson_addr()
            if ja and ja != self.jetson:
                self.log("the Jetson's address changed from %s to %s (its DHCP lease): "
                         "held sessions drop and tls-live, which names %s, fails" % (self.jetson, ja, self.jetson))
                self.jetson = ja
            #
            # The hourly look at the board: not while it does not answer,
            # and never ending the run if it stops answering in the middle.
            # It ended one three minutes into a Wi-Fi outage (2026-12-03):
            # memtags' console session was refused, and nothing caught it.
            #
            if time.time() >= nexttags and outage is not None:
                nexttags += 3600
            elif time.time() >= nexttags:
                nexttags += 3600
                try:
                    self.memtags(time.strftime('%H%M'))
                    rr = self.probe()
                except Exception as e:
                    self.log('hourly look failed: %s' % e)
                    rr = None
            else:
                rr = None
            if rr is not None:
                self.res = rr
                for l in sel:
                    if self.state[l['name']] == 'run':
                        miss2 = self.gate(l, rr)
                        if miss2:
                            self.state[l['name']] = 'lost at %s: %s' % (now(), '; '.join(rr[x][1] for x in miss2))
                            self.log('load %s LOST: %s' % (l['name'], self.state[l['name']]))
            if n % 15 == 0:
                self.log('t=%dm main %s heap %s; ticks %s; failures %s' % (
                    (time.time() - self.t0) / 60, pools.get('main', ('?',))[0] if not miss else '?',
                    pools.get('heap', ('?',))[0] if not miss else '?', ticks if not miss else '?', self.failcount))
        if outage is not None:
            self.outages.append((outage, time.time()))
        if alarm:
            self.log('ALARM: ' + alarm)
        elif self.stop.is_set():
            self.log('stopped early (SIGTERM)')
        # the end (stopped early: no batteries after, so a SIGTERM ends it quickly)
        early = self.stop.is_set()
        self.stop.set()
        try:
            self.sh('rm -f /tmp/soak/run', limit=20)
        except Exception:
            pass
        time.sleep(40)
        try:
            self.sample(n + 1)
        except Exception:
            pass
        self.memtags('end')
        if a.batteries and not alarm and not early:
            self.batteries('after')
        self.summary(alarm, sel)

    # summary -----------------------------------------------------------------
    def summary(self, alarm, sel):
        rows = [l.rstrip('\n').split('\t') for l in open(os.path.join(self.dir, 'samples.tsv'))][1:]
        def series(col):
            return [(int(r[1]), int(r[col])) for r in rows if len(r) > col and r[col].isdigit()]
        def floor(s, at, w=6):
            vals = [v for t, v in s if abs(t - at) <= w * 60]
            return min(vals) if vals else None
        #
        # The trend: a line fitted to each half hour's floor, from an hour
        # in. The first hour is the loads starting -- the TCP conversation
        # table filling to its high-water mark, queues being made -- and
        # first-to-last floors read that as growth: a Zero 2 W's 3-hour run
        # (2026-11-21) said +709 KB/h, its floors flat to 0.1 MB for the
        # last two hours. None for a run too short to have two half hours
        # after the first.
        def trend(s):
            if not s:
                return None
            t0 = s[0][0] + 3600
            pts = {}
            for t, v in s:
                if t >= t0:
                    k = (t - t0) // 1800
                    pts[k] = min(pts.get(k, v), v)
            if len(pts) < 2:
                return None
            xs = [k * 0.5 + 0.25 for k in pts]; ys = list(pts.values())
            mx, my = sum(xs) / len(xs), sum(ys) / len(ys)
            den = sum((x - mx) ** 2 for x in xs)
            return sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / den if den else None
        out = []
        out.append('soak %s %s' % (self.info.name, os.path.basename(self.dir)))
        out.append('kernel %s bytes, sha1 %s; driven over %s; %s' % (self.kernel[0], self.kernel[1],
                   'network console' if self.cons else 'serial', 'ALARM: ' + alarm if alarm else 'no alarm'))
        out.append('options: %s; length %.1f h' % (self.options(), (time.time() - self.t0) / 3600))
        if self.outages:
            out.append('network outages: %d, %.0f min in all (%s); failures counted in them are the outage\'s' % (
                len(self.outages), sum(e - b for b, e in self.outages) / 60,
                ', '.join('%s-%s' % (time.strftime('%H:%M', time.localtime(b)), time.strftime('%H:%M', time.localtime(e)))
                          for b, e in self.outages)))
        if self.cons:
            out.append('console sessions opened by this run: %d (one kept for commands, plus one per held load and upload)' % self.cons.sessions)
        if self.hres.waits:
            out.append('host contention: ' + ', '.join('%s %.0f s' % kv for kv in self.hres.waits.items()))
        out.append('')
        out.append('%-10s %-6s %8s %8s %8s  %s' % ('load', 'state', 'runs', 'passes', 'fails', 'note'))
        last = rows[-1] if rows else None
        ticks = json.loads(last[7]) if last and len(last) > 7 and last[7] else {}
        for l in sel:
            s = self.state.get(l['name'], '?'); kind = s.split(':')[0].split(' ')[0]
            passes = ticks.get(l['name'], self.hostpass.get(l['name'], 'held' if l['name'] in ('vm', 'vmstress', 'flood') else 0))
            runs = getattr(self, 'runs', {}).get(l['name'], '-' if not l['board'] else 0)
            out.append('%-10s %-6s %8s %8s %8s  %s' % (l['name'], kind, runs if kind != 'skip' else '-',
                       passes if kind == 'run' or kind == 'lost' else '-',
                       self.failcount.get(l['name'], 0) if kind != 'skip' else '-', s[len(kind):].lstrip(': ') or l['what']))
        out.append('')
        for col, name in ((2, 'main'), (3, 'heap'), (4, 'image')):
            s = series(col)
            if len(s) > 12:
                a, b = floor(s, s[min(10, len(s) - 1)][0]), floor(s, s[-1][0])
                tr = trend(s)
                out.append('%-5s floor %d -> %d bytes; after the first hour %s' % (name, a, b,
                           '%+.0f bytes/h (half-hour floors)' % tr if tr is not None else 'too short to say'))
        wt = ticks.get('sd-write', 0) * self.iv['sdw_kb'] * 1024; nt = ticks.get('nvme-write', 0) * self.iv['nvw_kb'] * 1024
        out.append('written: SD %.1f MB (files), NVMe raw %.1f MB (%s); raw SD never' % (
            wt / 1e6, nt / 1e6, self.scratch.get('nvme', 'no scratch: never')))
        if self.fsgo:
            # each cycle's files (40 of 8 KB), before each file system's own metadata
            out.append('written: kfs %d cycles, gefs %d cycles (%.1f MB of files each at most) on %s' % (
                ticks.get('kfs', 0), ticks.get('gefs', 0), max(ticks.get('kfs', 0), ticks.get('gefs', 0)) * 40 * 8192 / 1e6,
                self.scratch.get('fs')))
        for k, v in sorted(self.vfps.items()):
            f = sorted(x[0] for x in v)
            out.append('video %-6s %d readings; median %.1f fps, slowest %.1f; frames skipped %d' % (
                k, len(v), f[len(f) // 2], f[0], sum(x[1] for x in v)))
        if self.lat:
            avgs = sorted(x[0] for x in self.lat); mx = max(x[1] for x in self.lat)
            out.append('latency  %d samples; median avg %.2f ms, worst max %.2f ms, samples with loss %d' % (
                len(self.lat), avgs[len(avgs) // 2], mx, sum(1 for x in self.lat if x[2])))
        if self.churnres:
            out.append('churn    %d rounds; conversations %s' % (len(self.churnres), ' '.join('%d->%d' % (b, a) for b, a, _ in self.churnres[-6:])))
        for col, name in ((8, 'procs'), (9, 'tcp conversations'), (10, 'clock drift (s)')):
            s = [r[col] for r in rows if len(r) > col and r[col].lstrip('-').isdigit()]
            if s:
                out.append('%-17s first %s, last %s, min %s, max %s' % (name, s[0], s[-1], min(s, key=int), max(s, key=int)))
        t = [float(r[6]) for r in rows if len(r) > 6 and re.match(r'^\d+\.\d+$', r[6])]
        if t:
            st = sorted(t)
            out.append('cpu temp (C)      first %.1f, last %.1f, median %.1f, max %.1f' % (t[0], t[-1], st[len(st) // 2], st[-1]))
        th = [int(r[13], 16) for r in rows if len(r) > 13 and r[13].startswith('0x')]
        if th:
            # bits 0-3 now, 16-19 since boot: under-voltage, ARM clock capped, throttled, soft temperature limit
            names = ('under-voltage', 'arm clock capped', 'throttled', 'soft temp limit')
            now_ = [sum(1 for x in th if x & (1 << b)) for b in range(4)]
            ever = th[-1] >> 16
            out.append('throttled         %d samples; %s; since boot: %s' % (len(th),
                ', '.join('%s in %d' % (names[b], now_[b]) for b in range(4)),
                ', '.join(names[b] for b in range(4) if ever & (1 << b)) or 'none'))
        if getattr(self, 'complaints', None):
            out.append('kernel complaints on serial: ' + ', '.join('%s x%d' % kv for kv in self.complaints.items()))
        for k, v in self.rates.items():
            ins = sorted(x[0] for x in v); outs = sorted(x[1] for x in v)
            out.append('%-7s %d transfers; median in %.0f, out %.0f Mbit/s' % (k, len(v), ins[len(ins) // 2], outs[len(outs) // 2]))
        tags = sorted(glob.glob(os.path.join(self.dir, 'memtags', '*.txt')), key=os.path.getmtime)
        if len(tags) >= 2:
            out.append('')
            out.append('call sites that grew most (memtags %s -> %s):' % (os.path.basename(tags[1] if len(tags) > 2 else tags[0]), os.path.basename(tags[-1])))
            out += self.tagdiff(tags[1] if len(tags) > 2 else tags[0], tags[-1])
        if self.batt:
            out.append('')
            out += ['battery %s %s: %s' % (b, w, r) for (b, w), r in sorted(self.batt.items())]
        text = '\n'.join(out) + '\n'
        open(os.path.join(self.dir, 'summary.txt'), 'w').write(text)
        print(text)
        os.makedirs(SOAKHOME, exist_ok=True)
        led = os.path.join(SOAKHOME, 'ledger.tsv')
        new = not os.path.exists(led)
        if not new:
            # the heap's slope was added as a last column (2026-11-12); older rows leave it empty
            lines = open(led).read().split('\n')
            if lines and lines[0].startswith('start\t') and 'heap_per_h' not in lines[0]:
                lines[0] += '\theap_per_h'; open(led, 'w').write('\n'.join(lines))
        with open(led, 'a') as f:
            if new:
                f.write('start\tboard\tkernel_sha1\tkernel_bytes\thours\toptions\tresult\tfails\tmain_per_h\tskipped\trun_dir\theap_per_h\n')
            def slope(col):
                tr = trend(series(col))
                return '' if tr is None else '%.0f' % tr
            f.write('%s\t%s\t%s\t%s\t%.1f\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' % (
                time.strftime('%Y-%m-%d %H:%M', time.localtime(self.t0)), self.info.name, self.kernel[1], self.kernel[0],
                (time.time() - self.t0) / 3600, self.options().replace(' ', ','),
                'ALARM' if alarm else 'ok', sum(self.failcount.values()), slope(2),
                ','.join(n for n, s in self.state.items() if s.startswith('skip')), self.dir, slope(3)))

    def tagdiff(self, fa, fb):
        def load(f):
            d = {}
            for l in open(f):
                m = re.match(r'\s*(\d+)\s+(\d+)\s+(0x[0-9a-f]+)', l)
                if m:
                    d[m.group(3)] = (int(m.group(1)), int(m.group(2)))
            return d
        a, b = load(fa), load(fb)
        diff = sorted(((b.get(k, (0, 0))[0] - a.get(k, (0, 0))[0], k) for k in set(a) | set(b)), reverse=True)[:10]
        elf = self.a.elf
        names = {}
        if elf and os.path.exists(elf):
            pcs = [k for _, k in diff]
            res = subprocess.run(['llvm-symbolizer', '--obj=' + elf] + pcs, capture_output=True, text=True).stdout.strip().split('\n\n')
            names = {pc: r.split('\n')[0] for pc, r in zip(pcs, res)}
        return ['  %+9d bytes  %4d -> %-4d blocks  %s %s' % (g, a.get(k, (0, 0))[1], b.get(k, (0, 0))[1], k, names.get(k, ''))
                for g, k in diff if g]


def main():
    p = argparse.ArgumentParser(description='one soak for every Raspberry Pi (docs/SOAK.md)')
    p.add_argument('--board', required=True, help='a name in ~/pitools/boards')
    p.add_argument('--hours', type=float, default=12)
    p.add_argument('--outage-max', type=float, default=120,
                   help='minutes a board that stops answering is waited for before it is an alarm')
    p.add_argument('--profile', choices=sorted(PROFILES), default='normal', help='intensity of every area')
    p.add_argument('--stress', type=lambda s: s.split(','), default=[], help='areas raised to stress: ' + ','.join(AREAS))
    p.add_argument('--scratch', action='append', default=[], help='DEV=PART that may be written: nvme=PART raw, fs=PART (an NVMe partition) for kfs and gefs, 1 GB each at its start, e.g. fs=nvme0p3')
    p.add_argument('--vmstress', action='store_true')
    p.add_argument('--flood', action='store_true', help='console flood as a load')
    p.add_argument('--batteries', action='store_true', help='Ethernet, Bluetooth and GPIO batteries before and after')
    p.add_argument('--card', action='store_true', help='card.py against this tree first')
    p.add_argument('--serial-only', action='store_true')
    p.add_argument('--i2c-addr', default='0x50', help='the I2C device the i2c load reads (it must acknowledge)')
    p.add_argument('--loops-vm', type=int, default=None, help='VM for the board loops (default: 1 when the board has one that sees what they need, else 0)')
    p.add_argument('--dry', action='store_true', help='probe and print the plan; change nothing on the board')
    p.add_argument('--loads', type=lambda s: s.split(','), default=None)
    p.add_argument('--skip', type=lambda s: s.split(','), default=[])
    p.add_argument('--elf', help='the running kernel\'s ELF, to name memtags call sites')
    p.add_argument('--bt-host', default=None,
                   help='an ssh host whose Bluetooth (paired with the board, sudo -n for l2ping) the bt and bt-data loads run from; '
                        'default this host\'s hci0. The Jetson\'s Realtek drops one-way links (docs/SOAK.md)')
    a = p.parse_args()
    run = Run(a)
    signal.signal(signal.SIGTERM, lambda *x: run.stop.set())
    run.main()

if __name__ == '__main__':
    main()
