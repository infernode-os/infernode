#!/bin/bash
#
# gefs_hostsync_test.sh -- gefs(4) on a file of the host's has the host
# put its commits on the disk, in their order.
#
# gefs_crash_test.sh takes it that a flush in gefs's journal (-W) is a
# flush of the disk.  On a host's file it was nothing at all: devflush()
# wrote only to sd(3)'s ctl.  A shim preloaded into emu logs each write
# and each fsync of the disk's file, as the host is asked for them, and
# fails them when told:
#
#	order	the host's writes and flushes are the journal's, one for
#		one, for a ream, commits, a snapshot and a halt
#	fail	an fsync that fails with EIO: the sync fails, the file
#		system is read only, and nothing more is written to the disk
#	behind	a big write is flushed as it goes, not left for the commit to
#		wait for; and if that flush fails, read only as well
#	refuse	a file that cannot be synced (EINVAL): said, and used
#
# Skips (exit 77) with no emulator, off Linux, and with no C compiler.
# macOS's F_FULLFSYNC and Windows's FlushFileBuffers are not reached here.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/disk/gefs.dis" ] || { echo "SKIP: no dis/disk/gefs.dis"; exit 77; }
[ "$(uname -s)" = Linux ] || { echo "SKIP: the shim is Linux's"; exit 77; }
command -v cc >/dev/null || { echo "SKIP: no C compiler"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/gefssync.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }

cat > "$D/shim.c" <<'E2'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
/* each line is one write to a file opened to append: no lock */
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
static void say(const char *s)
{
	static int fd = -1;
	if(fd < 0)
		fd = open(getenv("SHIMLOG"), O_WRONLY|O_CREAT|O_APPEND|O_CLOEXEC, 0666);
	if(write(fd, s, strlen(s)) < 0)
		abort();
}
ssize_t pwrite64(int fd, const void *b, size_t n, off64_t o)
{
	static ssize_t (*w)(int, const void*, size_t, off64_t);
	char s[64];
	ssize_t r;
	if(w == NULL) w = dlsym(RTLD_NEXT, "pwrite64");
	r = w(fd, b, n, o);
	if(ours(fd)){
		snprintf(s, sizeof s, "W %lld %zd\n", (long long)o, r);
		say(s);
	}
	return r;
}
ssize_t pwrite(int fd, const void *b, size_t n, off_t o) { return pwrite64(fd, b, n, o); }
static int sync1(int fd, const char *name)
{
	int (*f)(int) = dlsym(RTLD_NEXT, name);
	char *w = getenv("SHIMFAIL");
	if(!ours(fd))
		return f(fd);
	/* "all", or a file which when it is there has every fsync fail */
	if(w != NULL && strcmp(w, "all") == 0){
		say("R\n");
		errno = EINVAL;
		return -1;
	}
	if(w != NULL && access(w, F_OK) == 0){
		say("E\n");
		errno = EIO;
		return -1;
	}
	say("F\n");
	return f(fd);
}
int fsync(int fd) { return sync1(fd, "fsync"); }
int fdatasync(int fd) { return sync1(fd, "fdatasync"); }
E2
cc -shared -fPIC -o "$D/shim.so" "$D/shim.c" -ldl || { echo "SKIP: the shim does not build"; exit 77; }

# emu, shimmed, on a script: run LOG FAIL SCRIPT
run() {
	printf '%s\necho SCRIPT^DONE\necho halt > /dev/sysctl\n' "$3" > "$D/run.sh"
	with_timeout 300 env LD_PRELOAD="$D/shim.so" SHIMLOG="$D/$1" ${2:+SHIMFAIL="$2"} \
		"$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" 2>&1
}
disk() { rm -f "$D/g.img"; truncate -s 256M "$D/g.img"; }
mkdir "$D/m" "$D/a"
head -c 3000000 /dev/urandom > "$D/big"

# order
disk
out=$(run ream.log "" "load std
disk/gefs -r \`{cat /dev/user} $T/g.img")
case "$out" in *SCRIPTDONE*) ;; *) check 1 "ream" "$out" ;; esac
[ "$(tail -n 1 "$D/ream.log" 2>/dev/null)" = F ]
check $? "a ream ends with a flush the host is given" "$(tail -n 3 "$D/ream.log" 2>&1)"

out=$(run host.log "" "load std
disk/gefs -W $T/journal -M main:$T/m -M adm:$T/a $T/g.img
cp $T/big $T/m/big
echo sync > $T/a/ctl
echo one > $T/m/one
echo snap main s1 > $T/a/ctl
echo two > $T/m/one
rm $T/m/big
echo sync > $T/a/ctl
echo halt > $T/a/ctl")
case "$out" in *SCRIPTDONE*) ;; *) check 1 "workload" "$out" ;; esac
msg=$(python3 -I - "$D/journal" "$D/host.log" 2>&1 <<'E2'
import sys
Blk = 16384
j = open(sys.argv[1], 'rb').read()
want = []
i = 0
while i < len(j):
    if j[i:i+1] == b'W':
        want.append('W %d %d' % (int.from_bytes(j[i+1:i+9], 'big'), Blk))
        i += 9 + Blk
    elif j[i:i+1] == b'F':
        want.append('F')
        i += 1
    else:
        sys.exit('bad journal at %d' % i)
try:
    got = open(sys.argv[2]).read().split('\n')[:-1]
except OSError as e:
    sys.exit(str(e))
nf = want.count('F')
if nf < 10 or len(want) - nf < 100:
    sys.exit('the workload is too small: %d writes, %d flushes' % (len(want)-nf, nf))
# the first is flushinit's, which asks whether the file can be flushed
if not got or got[0] != 'F':
    sys.exit('no flush as the disk is opened; %d of the host\'s flushes, %d of gefs\'s'
        % (got.count('F'), nf))
got = got[1:]
if got != want:
    n = next((k for k, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
    sys.exit('event %d: the host had %s, gefs %s' % (n, got[n:n+3], want[n:n+3]))
print('%d writes, %d flushes' % (len(want)-nf, nf))
E2
)
check $? "the host has gefs's writes and flushes, in order${msg:+ ($msg)}" "$msg"

# fail
out=$(run fail.log "$D/failnow" "load std
disk/gefs -M main:$T/m -M adm:$T/a $T/g.img
echo before > $T/m/before
echo sync > $T/a/ctl
echo after > $T/m/after
echo > $T/failnow
echo sync > $T/a/ctl
if {cp $T/big $T/m/more} {echo STILL^WRITABLE} {echo READ^ONLY}
cat $T/m/before
sleep 7")
case "$out" in *SCRIPTDONE*READONLY*|*READONLY*SCRIPTDONE*) r=0 ;; *) r=1 ;; esac
check $r "a flush that fails leaves the file system read only" "$out"
case "$out" in *"gefs: flush "*) r=0 ;; *) r=1 ;; esac
check $r "and is said" "$out"
[ "$(grep -c '^E' "$D/fail.log")" -ge 1 ] && ! sed '1,/^E/d' "$D/fail.log" | grep -q '^W'
check $? "and nothing is written to the disk after it" "$(sed '1,/^E/d' "$D/fail.log" | head -5)"
rm -f "$D/failnow"
out=$(run again.log "" "load std
disk/gefs -c $T/g.img
disk/gefs -M main:$T/m -M adm:$T/a $T/g.img
cat $T/m/before
echo halt > $T/a/ctl")
printf '%s\n' "$out" | grep -qx ok && printf '%s\n' "$out" | grep -qx before
check $? "the disk is as the last good commit left it" "$out"

# behind
disk
head -c 100000000 /dev/urandom > "$D/huge"
out=$(run behind.log "" "load std
disk/gefs -r \`{cat /dev/user} $T/g.img
disk/gefs -M main:$T/m -M adm:$T/a $T/g.img
cp $T/huge $T/m/huge
cmp $T/huge $T/m/huge && echo HUGE^SAME
echo halt > $T/a/ctl
disk/gefs -c $T/g.img")
printf '%s\n' "$out" | grep -qx HUGESAME && printf '%s\n' "$out" | grep -qx ok
check $? "a big write is whole, and the disk checks" "$out"
# flushes begin 2048 blocks apart at most, and a request's few more
most=$(awk '/^F/ { n = 0 } /^W/ { if(++n > m) m = n } END { print m+0 }' "$D/behind.log")
[ "$most" -gt 0 ] && [ "$most" -le 2200 ]
check $? "it is flushed as it goes ($most blocks at most between flushes)" "over 2200"
out=$(run behindfail.log "$D/failnow" "load std
disk/gefs -M main:$T/m -M adm:$T/a $T/g.img
echo > $T/failnow
if {cp $T/huge $T/m/huge2} {echo STILL^WRITABLE} {echo READ^ONLY}
cmp $T/huge $T/m/huge && echo HUGE^SAME")
rm -f "$D/failnow"
printf '%s\n' "$out" | grep -qx READONLY && printf '%s\n' "$out" | grep -qx HUGESAME
check $? "a flush that fails in a big write leaves it read only" "$out"
rm -f "$D/huge"

# refuse
disk
out=$(run refuse.log all "load std
disk/gefs -r \`{cat /dev/user} $T/g.img
disk/gefs -M main:$T/m -M adm:$T/a $T/g.img
echo kept > $T/m/kept
echo sync > $T/a/ctl
cat $T/m/kept
echo halt > $T/a/ctl
disk/gefs -c $T/g.img")
printf '%s\n' "$out" | grep -qx kept && printf '%s\n' "$out" | grep -qx ok
check $? "a file that cannot be flushed is used all the same" "$out"
[ "$(printf '%s\n' "$out" | grep -c 'cannot be flushed')" = 2 ]
check $? "and that is said once by the ream and once by the server" "$out"
exit $rc
