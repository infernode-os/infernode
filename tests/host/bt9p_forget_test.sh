#!/bin/bash
#
# tests/host/bt9p_forget_test.sh
#
# bt9p(4) forgetting a device writes its keys file again without it.  When
# the file could not be read that was an empty file, and success: every
# pairing was gone.  A shim preloaded into emu fails one read of the file:
# the first is at start, the second forget's.  btmock(4) is the radio.
#
# Skips (exit 77) with no emulator, off Linux, and with no C compiler.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ "$(uname -s)" = Linux ] || { echo "SKIP: the shim is Linux's"; exit 77; }
command -v cc >/dev/null || { echo "SKIP: no C compiler"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/btforget.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }

cat > "$D/shim.c" <<'E2'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static int nth;
static int fails(int fd)
{
	char l[64], p[4096], *w = getenv("FAILREAD");
	ssize_t n;
	snprintf(l, sizeof l, "/proc/self/fd/%d", fd);
	if(w == NULL || (n = readlink(l, p, sizeof p - 1)) < 0)
		return 0;
	p[n] = 0;
	if(strstr(p, "/btkeys") == NULL || ++nth != atoi(w))
		return 0;
	errno = EIO;
	return 1;
}
ssize_t read(int fd, void *b, size_t n)
{
	static ssize_t (*r)(int, void*, size_t);
	if(r == NULL) r = dlsym(RTLD_NEXT, "read");
	return fails(fd) ? -1 : r(fd, b, n);
}
ssize_t pread64(int fd, void *b, size_t n, off64_t o)
{
	static ssize_t (*r)(int, void*, size_t, off64_t);
	if(r == NULL) r = dlsym(RTLD_NEXT, "pread64");
	return fails(fd) ? -1 : r(fd, b, n, o);
}
ssize_t pread(int fd, void *b, size_t n, off_t o) { return pread64(fd, b, n, o); }
E2
cc -shared -fPIC -o "$D/shim.so" "$D/shim.c" -ldl || { echo "SKIP: the shim does not build"; exit 77; }

mkdir "$D/net"
cat > "$D/run.sh" <<E2
load std
auth/factotum
btmock -a 'b8:27:eb:00:00:42' -t 100 /chan/btmock &
sleep 1
bt9p -t /chan/btmock -m $T/net -k $T/btkeys
echo up > $T/net/bt/ctl
if {echo forget aa:aa:aa:aa:aa:01 > $T/net/bt/ctl} {echo forgotten} {echo not forgotten}
echo halt > '#c/sysctl'
E2
run() {
	for i in 1 2 3; do
		echo "key proto=btlink addr=aa:aa:aa:aa:aa:0$i type=5 !key=000102030405060708090a0b0c0d0e0f"
	done > "$D/btkeys"
	FAILREAD=$1 LD_PRELOAD="$D/shim.so" with_timeout 30 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" < /dev/null > "$D/out" 2>&1
	left=$(grep -c . "$D/btkeys")
}
run 0
[ "$left" = 2 ] && grep -q '^forgotten' "$D/out"; check $? "a device is forgotten, the others kept" "$left left; $(tail -3 "$D/out")"
run 2
[ "$left" = 3 ]; check $? "a keys file that cannot be read is not written over" "$left keys left of 3"
grep -q '^not forgotten' "$D/out"; check $? "and forget fails" "$(tail -3 "$D/out")"
[ $rc = 0 ] && echo "PASS: bt9p_forget_test"
exit $rc
