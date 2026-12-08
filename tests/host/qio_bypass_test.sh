#!/bin/sh
#
# tests/host/qio_bypass_test.sh
#
# The queue writers (os/port/qio.c, emu/port/qio.c) read a queue's
# bypass callback once before testing and calling it, and `qiwrite`
# sends each Block through the bypass instead of queueing it; checked by
# reading the source. `qiwrite` ignored the bypass, and `qbwrite` called
# a pointer it read again after its nil check (9front 1e0f61fb). No
# emulator needed.
#

set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)

for src in "$root/os/port/qio.c" "$root/emu/port/qio.c"; do
	qb=$(sed -n '/^qbwrite(/,/^}/p' "$src")
	qi=$(sed -n '/^qiwrite(/,/^}/p' "$src")
	case "$qb" in
	*'void (*bypass)(void*, Block*);'*'if((bypass = q->bypass) != nil)'*'(*bypass)(q->arg, b)'*) ;;
	*) echo "FAIL: $src qbwrite does not call a stable bypass pointer" >&2; exit 1 ;;
	esac
	case "$qi" in
	*'void (*bypass)(void*, Block*);'*'if((bypass = q->bypass) != nil)'*'(*bypass)(q->arg, b)'*'continue;'*) ;;
	*) echo "FAIL: $src qiwrite does not honor queue bypass" >&2; exit 1 ;;
	esac
done

echo "PASS: queue writers use a stable bypass callback and qiwrite honors it"
