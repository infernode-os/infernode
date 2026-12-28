#!/bin/bash
#
# tests/host/wiki_diskerror_test.sh
#
# The wiki's store (appl/cmd/wikifs/wiki.b) when its disk fails for a
# moment.  A map that could not be read was a map with no pages: a page
# added then was given the number of a page there already, for good.  A
# page's history that could not be opened was made again, empty: every
# earlier version was gone, and the edit taken.  A shim preloaded into
# emu fails the file that tests/wikidiskerror.b names, while it does.
#
# Skips (exit 77) with no emulator, off Linux, and with no C compiler.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ "$(uname -s)" = Linux ] || { echo "SKIP: the shim is Linux's"; exit 77; }
command -v cc >/dev/null || { echo "SKIP: no C compiler"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/wikidisk.XXXXXX")
trap 'rm -rf "$D"' EXIT
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }

cat > "$D/shim.c" <<'E2'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
/* is path the one that the file $FAILFILE names? */
static int fails(const char *path)
{
	static int (*o)(const char*, int, ...);
	static ssize_t (*r)(int, void*, size_t);
	char w[256], *f = getenv("FAILFILE");
	int fd, n, l = strlen(path);
	if(o == NULL) o = dlsym(RTLD_NEXT, "open");
	if(r == NULL) r = dlsym(RTLD_NEXT, "read");
	if(f == NULL || (fd = o(f, O_RDONLY)) < 0)
		return 0;
	n = r(fd, w, sizeof w - 1);
	close(fd);
	if(n <= 0)
		return 0;
	w[n] = 0;
	return l >= n && strcmp(path + l - n, w) == 0;
}
static int fdfails(int fd)
{
	char l[64], p[4096];
	ssize_t n;
	snprintf(l, sizeof l, "/proc/self/fd/%d", fd);
	if((n = readlink(l, p, sizeof p - 1)) < 0)
		return 0;
	p[n] = 0;
	return fails(p);
}
#define OPEN(name) int name(const char *p, int m, ...) { \
	static int (*f)(const char*, int, ...); va_list a; int c; \
	va_start(a, m); c = m & O_CREAT ? va_arg(a, int) : 0; va_end(a); \
	if(f == NULL) f = dlsym(RTLD_NEXT, #name); \
	if((m & O_ACCMODE) == O_RDWR && (m & (O_CREAT|O_TRUNC)) == 0 && fails(p)) { errno = EIO; return -1; } \
	return f(p, m, c); }
OPEN(open)
OPEN(open64)
ssize_t read(int fd, void *b, size_t n)
{
	static ssize_t (*r)(int, void*, size_t);
	if(r == NULL) r = dlsym(RTLD_NEXT, "read");
	if(fdfails(fd)) { errno = EIO; return -1; }
	return r(fd, b, n);
}
ssize_t pread64(int fd, void *b, size_t n, off64_t o)
{
	static ssize_t (*r)(int, void*, size_t, off64_t);
	if(r == NULL) r = dlsym(RTLD_NEXT, "pread64");
	if(fdfails(fd)) { errno = EIO; return -1; }
	return r(fd, b, n, o);
}
ssize_t pread(int fd, void *b, size_t n, off_t o) { return pread64(fd, b, n, o); }
E2
cc -shared -fPIC -o "$D/shim.so" "$D/shim.c" -ldl || { echo "SKIP: the shim does not build"; exit 77; }

mkdir -p "$D/d"
: > "$D/d/map"
FAILFILE="$D/fail" LD_PRELOAD="$D/shim.so" with_timeout 30 "$EMU" -c1 -r"$ROOT" /dis/tests/wikidiskerror.dis "/tmp/${D##*/}" < /dev/null > "$D/out" 2>&1
said() { grep -q "^$1\$" "$D/out"; }
all=$(tr '\n' ';' < "$D/out")
said "one: taken" && said "two: refused"; check $? "a page is not added when the map cannot be read" "$all"
said "two again: taken" && [ "$(cat "$D/d/map")" = "$(printf '0 one\n1 two')" ]
check $? "and has a number of its own when it can" "$(cat "$D/d/map")"
said "edit: refused"; check $? "an edit is refused when the page's history cannot be opened" "$all"
said "edit again: taken" && [ "$(grep -c '^D' "$D/d/0.hist")" = 2 ]
check $? "and the history has every version after" "$(cat "$D/d/0.hist")"
[ $rc = 0 ] && echo "PASS: wiki_diskerror_test"
exit $rc
