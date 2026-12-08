#!/bin/sh
#
# tests/host/ipifc_unbound_test.sh
#
# `ipifcaddpref6` (os/ip/ipifc.c) takes the interface's medium once and
# refuses a nil medium, or one with no `pref2addr`, before calling it;
# checked by reading the source. On an unbound interface it dereferenced
# `ifc->m` (9front a2ba35c1). No emulator needed.
#

set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
src=$root/os/ip/ipifc.c

body=$(sed -n '/^ipifcaddpref6(/,/^}/p' "$src")
snapshot=$(printf '%s\n' "$body" | grep -nF 'm = ifc->m;' | cut -d: -f1)
guard=$(printf '%s\n' "$body" | grep -nF 'if(m == nil || m->pref2addr == nil)' | cut -d: -f1)
call=$(printf '%s\n' "$body" | grep -nF '(*m->pref2addr)(prefix, ifc->mac);' | cut -d: -f1)

if [ -z "$snapshot" ] || [ -z "$guard" ] || [ -z "$call" ] ||
   [ "$snapshot" -ge "$guard" ] || [ "$guard" -ge "$call" ]; then
	echo "FAIL: addpref6 can dereference an absent or changing medium" >&2
	exit 1
fi

echo "PASS: unbound addpref6 rejects before using the medium callback"
